# TASK-12 — Global review notes

A holistic, skeptical review pass across the whole delivered system (schema, adapters, service, routes, docs,
all 15 ADRs, and the logging/Swagger/e2e/Docker/Husky/CI additions), run cold against the actual code rather
than against what prior tasks' `## Result` sections claimed. Kept as its own file (rather than a new section
in `docs/design-decisions.md`) so that document — already long — stays the reviewer-facing synthesis, while
this one stays the raw, severity-ranked audit trail.

Every finding below states what's wrong, why it matters with a concrete scenario, and its disposition. Three
findings are non-trivial enough to become new followup tasks (`TASK-17`, `TASK-18`, `TASK-19`); three ADRs
(0003, 0005, 0007) got a short status addendum pointing at the relevant one — their original decisions still
stand, only an implementation or framing gap is noted. Two doc-only staleness issues were fixed directly in
this pass (see "Trivial fixes," below).

## Critical

None found. No data-loss, security-bypass, or crash-class bug surfaced in this pass.

## High

### H1 — On-demand sync runs on every `GET`, not only a cold cache, with no staleness gate

**Where:** `src/services/comment.service.ts:170-215` (`getCommentsForPost`), reasoning in
`docs/assumptions.md` ("Sync model") and [ADR 0007](decisions/0007-on-demand-sync-inside-get.md).

**What's wrong:** the cache-in-DB design is justified on three grounds — latency, platform rate limits, and
offline queryability — on the premise that a live platform call only happens when the cache is cold. ADR
0007's own "Consequences" section says "the first `GET` against a post with an empty cache pays the adapter's
latency inline," implying later reads don't. But the code has no staleness/TTL check: `getCommentsForPost`
calls `adapter.getComments(...)` unconditionally whenever `capabilities.getComments` is `true`, on *every*
call — including every page of the same post's pagination and every repeat request.

**Why it matters:** a client polling a popular post's comments every few seconds — a realistic UI pattern —
causes every single poll to hit the live platform API, spending that platform's rate-limit quota exactly as
fast as the rejected live-passthrough alternative would have. The entire rationale for choosing cache-in-DB
over live-passthrough only holds for the first request against a given post; every subsequent read pays the
same cost the design was chosen to avoid.

**Test-coverage gap:** no test in `comment.service.test.ts` asserts call counts across repeated
`getCommentsForPost` calls (checked via `grep` for `toHaveBeenCalled`/call-count assertions — none exist), so
this shipped without anything flagging it.

**Disposition:** recorded as `roadmap/tasks/TASK-19-gate-on-demand-sync-behind-staleness-check.md` (touches
core service logic — not trivial). [ADR 0007](decisions/0007-on-demand-sync-inside-get.md) got a short
addendum pointing here.

### H2 — Pending replies are visible through `GET .../comments` during their in-flight window

**Where:** `src/db/postgres-comment.repository.ts:141-150` (`listCommentsForPost`'s filter:
`reply_status is null or reply_status <> 'failed'`) and `src/db/fake-comment.repository.ts:87-89`
(`isVisibleReply`, same logic). Contrasted against [ADR 0003](decisions/0003-reply-lifecycle-pending-failed-posted.md)
and `docs/schema.md` ("Reply lifecycle"), both of which state "a client never observes a `pending` reply."

**What's wrong:** `replyToComment` (`src/services/comment.service.ts:266-309`) inserts a `pending` row, then
calls the platform adapter, then updates the row to `posted`/`failed`. There is a real window between insert
and resolution. `listCommentsForPost`'s filter excludes `failed` but not `pending` — so a `GET` landing in
that window returns the in-flight row, with `authorName: ''` (the literal placeholder
`insertPendingReply` writes), `externalId: ''` (mapped from `null` by `toComment`'s `?? ''`), and `createdAt`
equal to ingestion time rather than platform time (since `platformCreatedAt` is still `null`). Nothing in the
serialized response indicates the row is still pending — `origin`/`reply_status` are never exposed — so it
reads as a malformed ordinary comment, not a recognizable in-progress state.

**Why it matters:** under any real concurrent load (a second browser tab, a second API consumer, or just a
UI that re-fetches the list right after firing the reply POST), a caller can observe a blank-author,
empty-external-id row that may, moments later, silently disappear from the list entirely if the reply then
fails (`reply_status` flips to `'failed'`, which *is* filtered) — a comment the client already rendered
vanishing on the next poll with no explanation.

**Test-coverage gap:** `postgres-comment.repository.test.ts` tests that a `failed` reply is excluded from
`listCommentsForPost` but never asserts the `pending` case either way — the exact gap that let this ship.

**Disposition:** recorded as `roadmap/tasks/TASK-18-exclude-pending-replies-from-comment-listing.md` (a query
change is explicitly not "trivial" per this task's own rules). [ADR 0003](decisions/0003-reply-lifecycle-pending-failed-posted.md)
got a short addendum pointing here.

### H3 — Sync-detected soft-delete is documented but never implemented

**Where:** `src/services/comment.service.ts:118-153` (`syncComments`) never diffs a fetched batch against a
post's existing rows; contrasted against `docs/schema.md` ("Soft-delete stance": "on a re-sync, a native id
that no longer appears upstream gets `deleted_at = now()`") and [ADR 0005](decisions/0005-soft-delete-stance.md),
both of which state this as the schema's actual behavior, not a future extension.

**What's wrong:** `syncComments` only upserts whatever `adapter.getComments(...)` returns; it has no code path
that compares the fetched `externalId`s against what's already stored for that post and marks a
no-longer-present one deleted. Nothing anywhere in the codebase ever sets `comments.deleted_at` to a non-null
value (`grep -rn "deleted_at\s*=" src/` — the only write is `upsertPlatformComment`'s `deleted_at = null` on
conflict, an *un*-delete, never a delete).

**Why it matters:** a comment removed on the platform (author-deleted, moderated away) stays visible through
this API forever — directly contradicting the documented design and potentially surfacing content Blotato's
own customer no longer has any way to see reflected on the source platform.

**Related, smaller gap in the same area:** `findRecentReply` (`postgres-comment.repository.ts:190-203`) is
missing the `deleted_at is null` filter its own port doc (`comment.repository.ts:86-89`, "Every read here
also implements the `deleted_at is null` filter") claims every read implements. Harmless today only because
nothing sets `deleted_at` on a reply row yet — would silently start mattering the moment H3 is fixed.

**Disposition:** recorded as `roadmap/tasks/TASK-17-implement-sync-detected-soft-delete.md` (new diff logic +
a repository change — not trivial), bundled with the `findRecentReply` filter fix since both touch the same
sync/soft-delete area. [ADR 0005](decisions/0005-soft-delete-stance.md) got a short addendum pointing here.

## Medium

### M1 — The api-key comparison's length-mismatch early return is a timing side-channel

**Where:** `src/routes/comments.route.ts:200-209` (`isValidApiKey`):

```ts
if (providedBuffer.length !== expectedBuffer.length) return false;
return timingSafeEqual(providedBuffer, expectedBuffer);
```

**What's wrong:** the function is timing-safe *for two same-length buffers*, but the length check itself
branches before that comparison ever runs. A wrong-length guess returns near-instantly; a right-length,
wrong-content guess pays the full `timingSafeEqual` cost. An attacker with fine-grained timing access could,
in principle, use this to learn the correct key's length before brute-forcing its content — a strictly larger
search space than the content alone, but a real (if narrow) reduction versus a comparison that reveals
nothing about length either.

**Why it's Medium, not High:** this take-home's single-tenant, one-static-key deployment model means there's
no realistic remote attacker positioned to extract sub-millisecond timing signal over typical network jitter,
and API-key length is not treated as a secret in most real deployments (Blotato's own real key format is
presumably fixed-length and documented). The risk is real but narrow for this system's actual threat model.

**Disposition:** accepted — genuinely fixing this (e.g., HMAC-then-compare so both inputs are always hashed to
a fixed length before any comparison, regardless of the raw input's length) is a security-relevant logic
change, not trivial per this task's own rules, and the practical exposure here is low. Worth a one-line
mention in `docs/design-decisions.md` §7 if this went past a take-home; not filed as its own roadmap task
given the low real-world exposure at this system's actual scale.

### M2 — `docs/design-decisions.md`'s AI-usage note was stale past TASK-7

**Where:** `docs/design-decisions.md` ("AI-usage note").

**What's wrong:** the note described the dispatch/verify/record loop only through `TASK-7`, and said "all 9
ADRs" — both accurate when written, both stale now that `docs/decisions/` holds 15 ADRs and the same loop
continued unchanged through `TASK-9`–`TASK-16`.

**Why it matters:** a reviewer reading this note today would reasonably (and incorrectly) conclude the
documented process stopped applying after `TASK-7`, when in fact it's exactly what produced everything after
it too — including this review pass and its followups.

**Disposition:** fixed directly in this task (a doc-only addendum, not a rewrite of the existing numbered
list) — added a "Past TASK-7 (kept current, not rewritten)" paragraph noting the loop continued through
`TASK-16`, the current ADR count, and this review's own three followups.

### M3 — README never mentioned Swagger, the e2e tier, or CI

**Where:** `README.md`.

**What's wrong:** the README's "Where the required deliverables live" table (schema/API/code/design-decisions/
assumptions) was still fully accurate, but nothing anywhere in the README pointed at `docs/observability.md`,
`docs/e2e-testing.md`, `docs/ci.md`, or the `/docs` Swagger UI — all built in `TASK-9`–`TASK-15`, none
discoverable from the front door.

**Why it matters:** a reviewer who only reads the README (a reasonable first stop) would have no idea these
features exist unless they separately browsed `docs/` or `.github/workflows/`.

**Disposition:** fixed directly in this task — added a short "Beyond the four required operations" section
linking each addition to where it's actually documented, plus a pointer to this file.

## Low

### L1 — The adapter registry creates a brand-new instance on every call, with no cross-call state

**Where:** `src/platforms/registry.ts:26-34` (`getPlatformAdapter` calls `createAdapter()` fresh every
invocation) — the same instance-per-call behavior the stub adapters' own docstrings describe as deliberate
*for test isolation* (`x.adapter.ts:111-113`, `youtube.adapter.ts:95-96`), but which also applies to every
production call through the service, not just tests.

**Why it matters:** harmless today because nothing in the current adapters needs to persist state across
calls, but there's no natural place for a future real adapter to cache anything short-lived (an OAuth access
token, a local rate-limit counter) without changing this registry shape — worth knowing before a real adapter
is built, not before.

**Disposition:** accepted — no current functional impact; worth a mention in `docs/design-decisions.md` §7
("Real per-platform OAuth") if that item is ever picked up, since token caching would need this addressed
first.

### L2 — No automated guard keeps the `Platform` union and the migration's `CHECK` lists in sync

**Where:** `src/domain/types.ts:2-11` (`Platform` union) vs. the three identical 9-value lists in
`migrations/0001_init.sql:25-30,51-56,93-98`. Currently consistent (verified by direct comparison), but
nothing enforces that a future edit to one updates the other.

**Disposition:** accepted, no new followup filed — [ADR 0001](decisions/0001-platform-extensibility-mechanism.md)
already names this exact gap ("worth a lint/test if this scope grows") as a self-identified, deliberately
deferred item; re-flagging it here only confirms it's still true, not a new finding.

### L3 — Swagger's generated spec has no `500` response entry per route

**Where:** `src/routes/comments.route.ts` (`listCommentsSchema`/`replySchema` `response` blocks list `401`,
`404`/`422`, `502`, `503` but never `500`), vs. `docs/api.md` ("Errors" table), which documents "anything
unmapped → `500` → `internal_error`" as part of the taxonomy.

**Why it's Low:** Fastify doesn't require every possible status to have a schema — an unmatched status just
skips fast-json-stringify serialization, no functional impact — and documenting an "unexpected error" shape
per-route is unusual API-design practice generally.

**Disposition:** accepted — consistent with how most REST APIs document their error surface; not worth the
added schema noise for a status that, by definition, represents an undocumented failure mode.

### L4 — Inconsistent `additionalProperties` strictness between the two routes

**Where:** `src/routes/comments.route.ts` — `replySchema`'s body sets `additionalProperties: false`;
`listCommentsSchema`'s querystring does not, so unknown query params are silently ignored rather than
rejected.

**Disposition:** accepted — harmless (unknown query params being ignored is normal REST behavior); not worth
a schema change for consistency's own sake.

## Nit

### N1 — `.claude/rules/core/{determinism,anchors}.md` are still the kit's unfilled example rules

**Where:** `.claude/rules/core/determinism.md`, `.claude/rules/core/anchors.md` — both still contain their
literal "> **Example rule.** ... replace it with an invariant your own repo actually has" placeholder text,
and both scope to `packages/**`/`apps/**` globs that don't exist in this single-package repo.

**Disposition:** accepted — these were never customized because this project's own invariants
(shared-contract correctness, ordering/threading) are already covered by the `testing` skill's TDD-zone list
and `WORKFLOW.md`, not by these two kit example files; `docs/reuse-from-claude-kit.md` already documents the
decision to reuse selectively rather than fully port the kit's rule set. Leaving inert boilerplate in
`.claude/rules/core/` is cosmetic, not a defect in the delivered system.

### N2 — `PORT` isn't validated as numeric in `loadEnv`

**Where:** `src/config/env.ts:32` — `port: source.PORT ? Number(source.PORT) : 3000`. A non-numeric `PORT`
(e.g. a typo) silently becomes `NaN` rather than failing at startup with a clear message, the same way a
missing `DATABASE_URL`/`BLOTATO_API_KEY`/`TENANT_ID` does.

**Disposition:** accepted — `NaN` passed to Fastify's `listen({ port })` fails loudly at startup anyway (a
different, but still immediate and diagnosable, error); not worth its own validation branch for a variable
that already has a sane default.

## Confirmed clean (explicitly checked, no drift found)

- `docs/schema.md` vs. `migrations/0001_init.sql` — ERD, columns, constraints, and indexes all match.
- `docs/api.md`'s error-status table vs. `error-response.ts`'s `mapDomainError` — exact match, including after
  TASK-10's response-schema additions.
- `.env.example` lists every variable `loadEnv()` requires, plus `LOG_LEVEL`/`NODE_ENV` (read directly via
  `process.env` in `src/index.ts`, not `loadEnv`, but still documented).
- [ADR 0012](decisions/0012-swagger-dev-only-exposure.md)'s "Swagger is dev-only" claim — still true.
  `e2e/global-setup.ts:148` explicitly sets `NODE_ENV=production` for the spawned app (so `/docs` is absent in
  the e2e tier, matching the ADR), and neither CI job (`gate` or `e2e`) sets `NODE_ENV=production` for the
  unit-test gate, so nothing accidentally changed the dev/production branch's behavior.
- The `blotato-api-key` timing-safe comparison — timing-safe *given equal-length inputs* (see M1 for the one
  narrow gap in that guarantee).
- **The specific ambiguous-column-join pattern TASK-16 fixed** (`findCommentForTenant`) — checked every other
  method in `postgres-comment.repository.ts`: only one other method (`findPostForTenant`) joins two tables,
  and it already selects individually-qualified columns (`p.id`, `p.account_id`, ...), not the shared
  `COMMENT_COLUMNS` constant — no other method has this class of bug.
- [ADR 0008](decisions/0008-reply-idempotency-window.md)'s named concurrency gap (check-then-insert dedupe,
  not atomic) — confirmed unchanged by anything built after it; logging only adds an `info` line on a dedupe
  hit, and the e2e suite's reply/dedupe scenarios run serially, not concurrently, so nothing exercises or
  changes this risk profile.
- `docs/decisions/README.md`'s ADR index table — accurate, all 15 files present and correctly numbered/titled.
- `roadmap/README.md`'s task map — TASK-16 correctly recorded as a `followup`; this task added TASK-17/18/19
  the same way.
- Local gate: green throughout this review (see below).

## Trivial fixes made in this task

1. `docs/design-decisions.md` — added a short addendum to the AI-usage note (M2, above). No test applies to
   prose; verified by re-reading the rendered section.
2. `README.md` — added a "Beyond the four required operations" section linking to `docs/observability.md`,
   `docs/e2e-testing.md`, `docs/ci.md`, and this file (M3, above). No test applies; verified by re-reading.

No code, query, or schema changes were made in this task — every finding that touches logic, a query, or a
security-relevant check was recorded as a followup instead, per this task's own scope.

## Local gate

```
pnpm format   → Formatted 36 files in 5ms. No fixes applied.
pnpm lint     → Checked 36 files in 8ms. No fixes applied.
pnpm typecheck → (no output — clean)
pnpm test     → Test Files  10 passed (10) / Tests  86 passed (86)
```

Run again after this task's doc-only edits (ADR addenda, two new roadmap task files, the README/
design-decisions additions) to confirm nothing broke — same result, 86/86 passing.
