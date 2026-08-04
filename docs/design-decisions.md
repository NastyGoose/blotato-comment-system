# Design decisions

The take-home is explicit that Sabrina evaluates **reasoning**, not whether this solution matches her real
implementation. This doc is the reviewer-facing narrative for that reasoning: one section per major fork, each
stating what we chose, what we rejected, and why — cross-linked to the granular ADR log in
[`docs/decisions/`](decisions/README.md) rather than re-deriving it. The positions themselves live in
[`docs/assumptions.md`](assumptions.md), [`docs/schema.md`](schema.md), and [`docs/api.md`](api.md); this doc
ties those three together and adds the "what's next" and AI-usage notes the take-home separately asks for.

## 1. Sync model: cache-in-DB vs. live passthrough

**Context.** "Retrieve comments for a published post" could mean either serving a live call to the owning
platform's API on every request, or ingesting comments into our own store and serving reads from there.

**Decision.** Cache-in-DB. Comments are synced from each platform's API into Postgres; every `GET` reads from
our DB, never a live upstream call in the request's response path
([`docs/assumptions.md`](assumptions.md#sync-model-live-fetch-vs-cache-in-db)). Sync itself happens
**on-demand, inside** `getCommentsForPost` — not a separate endpoint, not a cron — so the read path stays a
single call from the caller's point of view while still keeping the cache warm ([ADR
0007](decisions/0007-on-demand-sync-inside-get.md)).

**Rejected alternative: live passthrough on every read.** Rejected on three grounds: latency (every read pays
the slowest platform's round trip, multiplied by however many platforms a workspace has connected), rate
limits (all 9 platforms throttle comment-listing endpoints; passthrough spends that quota on every page load
instead of absorbing it), and offline queryability (a cache survives a platform outage or token revocation
long enough to still answer reads). A **separate explicit sync endpoint/cron** was also considered and
rejected for this scope — with no cron wired (out of scope, see §7) it would leave any post no one proactively
synced permanently stale; folding sync into the read path gets "on-demand" behavior for free.

**Trade-off accepted.** Our data can lag the platform's true state between syncs; treated as acceptable for a
scheduling tool where comments aren't safety-critical. A sync failure (`UpstreamPlatformError`,
`RateLimitedError`) is *not* swallowed — it propagates rather than silently serving stale data, so a caller can
tell "up to date" from "sync is currently broken."

## 2. Normalized relational schema vs. per-platform JSON blob

**Context.** Nine platforms means nine different native comment shapes. One design stores each platform's raw
payload as a single `jsonb` column per row and skips canonical columns; the other normalizes shared fields
into real columns and isolates only the platform-specific extras.

**Decision.** Normalize what every platform's comment shares (`author_name`, `text`, `platform_created_at`, the
full id chain) into real columns; keep only fields with no canonical equivalent (a YouTube like count, an X
reply-restriction flag) in `comments.metadata jsonb`
([`docs/schema.md`](schema.md#why-not-a-json-blob-per-platform)). This is the DB-side mirror of the same split
the adapter boundary already makes in code (§3) — one decision, expressed twice.

**Rejected alternative: JSON-blob-per-platform, no canonical columns.** Rejected because the two required
operations — list comments for a post ordered, and find replies for a comment ordered — both filter and sort
on fields a database can only index/sort efficiently as real columns. A blob-only design pushes that cost onto
every read (extract-and-cast per row) and forces the service layer to know every platform's raw shape just to
paginate.

**Consequence.** Native fidelity isn't lost — it's just partitioned: shared shape gets queryability, platform
quirks still round-trip via `metadata` instead of being dropped or forcing a new column per platform.

## 3. The adapter/registry boundary

**Context.** "Support multiple platforms, more in future" is the axis this take-home is actually testing. The
question is where the extensibility seam sits and how narrow the interface across it should be.

**Decision.** One `PlatformAdapter` interface (`getComments`, `replyToComment`) returning a normalized
`AdapterComment` — deliberately `Omit<Comment, 'id' | 'postId'>`, not the full `Comment` type, because an
adapter cannot honestly produce our surrogate PK or a value the caller already gave it
([ADR 0006](decisions/0006-platform-adapter-boundary.md)). A static `Partial<Record<Platform, AdapterFactory>>`
registry resolves an adapter by platform id; adding platform #10 touches exactly four places (new adapter file,
one registry entry, widen the `Platform` union, widen the DB `CHECK` — [ADR
0001](decisions/0001-platform-extensibility-mechanism.md)) and nothing else. "Unsupported" is expressed at two
grains through one existing error type: a coarse, statically-readable `capabilities` flag per operation, and a
finer per-call `UnsupportedOperationError` for a structurally-impossible specific call (YouTube rejecting a
reply-to-a-reply) even when the coarse flag is `true`.

**Rejected alternatives.** A dynamic/pluggable runtime registry (config-driven registration) — rejected as
exactly the runtime-extensibility model the closed-`Platform`-union stance already ruled out in favor of
compile-time exhaustiveness checking. A single boolean "supported" flag with no finer signal — rejected because
it can't express the YouTube case without either falsely blocking all YouTube replies or silently letting an
invalid one through.

**Deliberately not generalized** (named, not silently omitted): no like/edit/delete/moderation operation on the
interface; no arbitrary custom-fields mechanism beyond the single `metadata` escape hatch; no capability finer
than "supported at all" (e.g. no `maxThreadDepth`) — threading-depth differences are handled entirely through
`parentCommentId`/`metadata.nativeParentId`, not a new capability axis. Only `x` and `youtube` have real
(stubbed) adapters; the other 7 platforms resolve to the same `UnsupportedOperationError` an unregistered
platform would, which is an honest signal, not a gap disguised as one.

## 4. Reply lifecycle + idempotency

**Context.** The brief asks for a reply that models "not yet confirmed by the platform" as
`pending`/`failed`/`posted`, while `docs/assumptions.md` separately commits replies to being posted
synchronously within the request with no row persisted on failure. Read literally these conflict: if nothing is
written until the outcome is known, when is `pending` ever observed?

**Decision.** The request stays synchronous end-to-end **from the caller's side** — no polling endpoint, a
failed call surfaces as an in-request error with no reply visible through the API — but internally the write
path inserts a `pending` row *before* calling the adapter, then updates it to `posted` (with the native id) or
`failed` after the call returns ([ADR 0003](decisions/0003-reply-lifecycle-pending-failed-posted.md)). The
`pending` row exists purely for crash-recovery: without it, a crash between "platform accepted the reply" and
"we recorded that" would leave nothing to detect a possible double-post against. `failed` rows are kept for
audit but are inert to every reader (`GET` and the dedupe lookup both only consider `pending`/`posted`),
matching "do not persist a local row" at the level of observable effect rather than literal writes.

Idempotency itself is a natural key, not a client-supplied header: `(accountId, parentCommentId, text)` scoped
to a fixed 5-minute server-side window ([ADR 0008](decisions/0008-reply-idempotency-window.md)). A retry within
the window short-circuits to the existing row instead of calling the adapter again; a `failed` prior attempt
never blocks a genuine retry.

**Rejected alternatives.** No `pending` state at all (write only after the call returns) — rejected for the
crash-recovery gap above. A hard `unique` DB constraint on the natural key instead of a partial index —
rejected because it would permanently forbid two genuinely identical replies posted months apart, which is a
real case, not just a retry. A client-supplied `Idempotency-Key` header — rejected as unnecessary ceremony for
this scope; a natural key is sufficient and doesn't ask API consumers to generate one.

**Named gap.** The dedupe check-then-insert is two separate operations, not atomic — two truly concurrent
identical requests can both pass the lookup and both post upstream. Accepted for this scope (a take-home reply
path is a single synchronous request, not a high-concurrency endpoint) and flagged rather than silently shipped
— see §7.

## 5. Threading model

**Context.** Platforms disagree sharply on thread depth: X and Bluesky support long reply chains, YouTube and
Instagram effectively cap at one visible level, Threads and TikTok sit in between. The schema needs one model
that doesn't force every platform into a depth it doesn't have.

**Decision.** A single self-referencing `comments.parent_comment_id` (nullable, `on delete set null`) — no
fixed `depth` column, no materialized path, no separate `comment_replies` table
([ADR 0004](decisions/0004-threading-self-join-not-separate-table.md)). A reply *is* a comment — same
author/text/timestamp/platform shape — so a second table would either duplicate every column or become a thin
wrapper pointing back at `comments`, doubling the write path for no benefit. `on delete set null` rather than
`cascade`: if a parent is ever hard-deleted, its replies survive as now-top-level rows rather than being wiped
out with it.

**Reconciling platform differences.** `parentCommentId` points at whatever comment a reply was actually posted
in reply to — ours if we have it, otherwise `null` with the platform's native parent id preserved in
`metadata.nativeParentId` for later resolution. Because a synced batch can contain a reply before its parent in
fetch order, resolution is a deliberate two-pass process: pass 1 upserts every comment with `parentCommentId`
untouched, pass 2 walks the batch and resolves any `nativeParentId` to a surrogate pointer via an
`externalId` lookup — independent of both in-batch order and prior syncs (ADR 0007).

**Rejected alternative: a fixed `depth`/materialized-path column.** Rejected because it would force picking one
platform's threading semantics as canonical and lose the others' actual shape. Rendering an arbitrary-depth
tree is left as a consumer-side reconstruction from parent pointers — acceptable because neither required
operation (list comments for a post, reply to a comment) needs a server-rendered nested tree.

## 6. REST shape

**Context.** The API needed to read like a native extension of Blotato's `/v2` surface (nested resources,
`blotato-api-key` auth, `accountId`-centric ownership) while resolving three gaps the task wording left open:
how a request resolves to a tenant, what status code an idempotency retry produces, and whether a
replies-thread endpoint belongs in this pass.

**Decision.** Two endpoints: `GET /v2/posts/:postId/comments` (paginated, ordered, triggers the on-demand sync
of §1 as an invisible internal step) and `POST /v2/comments/:commentId/replies` (synchronous reply, §4). Both
under `/v2`, both gated by `blotato-api-key`. **Pagination** is `limit`/`offset` (default `20`/`0`, `limit`
capped at `100`) rather than a cursor — `docs/assumptions.md` already scopes cursor pagination out for this
pass; offset is sufficient to prove out the read path, and a stable keyset cursor is the natural upgrade once
result sets are large enough for offset drift to matter. **Tenancy** resolves via one new required `TENANT_ID`
env var — one deployment, one tenant, no lookup table — since `docs/assumptions.md` explicitly puts *how* an
api key resolves to a tenant out of scope to redesign; this seam slots a real multi-tenant resolver in ahead of
the auth preHandler later without touching anything downstream ([ADR
0009](decisions/0009-rest-shape-tenant-resolution-and-error-taxonomy.md)).

**Error taxonomy**, enforced once in a single Fastify `setErrorHandler`, never a per-route try/catch:

| Domain error | Status | `code` |
| --- | --- | --- |
| `UnauthorizedError` | 401 | `unauthorized` |
| `NotFoundError` | 404 | `not_found` |
| `ValidationError` | 422 | `validation_error` |
| `UnsupportedOperationError` | 422 | `unsupported_operation` |
| `RateLimitedError` | 503 | `rate_limited` |
| `UpstreamPlatformError` | 502 | `upstream_error` |

`UnsupportedOperationError` maps to `422`, not `501` — the request is well-formed and addressed at a real
resource, it's this specific platform/operation combination that's impossible, which reads as "semantically
rejected," not "route not implemented." `RateLimitedError` gets its own `503` (pairs with actionable
retry-later semantics) distinct from a generic `502` upstream failure.

**Why no `409`.** The task's original wording lists `409` for an "idempotency conflict," but the §4 dedupe
model produces no conflict to signal: an identical retry within the window returns the same `201` and the same
body as the original call, indistinguishable from a first-time success. Inventing a `409` would mean exposing
an internal implementation detail (that a dedupe hit occurred) the design deliberately keeps invisible to the
caller — so `409` is unused by this API.

**Rejected: `GET /v2/comments/:commentId/replies`.** Considered (the task notes suggest it "for a thread") and
declined: the comment service exposes exactly `getCommentsForPost`/`replyToComment` — no method answers
"replies to comment X" directly. Building it would mean adding new service/repository surface (resolve a
comment → its post → filter descendants), which is domain logic, not a thin route composition, and would
violate "keep controllers thin." A caller can already reconstruct a thread from the post-comments endpoint by
filtering `parentCommentId` client-side — worth revisiting if a post's comment volume makes that client-side
filter wasteful (see §7).

## 7. What we'd do next

In priority order, the concrete gaps this submission names rather than hides:

- **Fix the reply-dedupe concurrency gap** (§4, [ADR 0008](decisions/0008-reply-idempotency-window.md)) — the
  check-then-insert dedupe is not atomic. A `pg_advisory_xact_lock` on a hash of the natural key, or a
  generated "window bucket" column backed by a real unique constraint, would close this without reintroducing
  the "blocks a legitimate repeat months later" problem a hard constraint alone would create.
- **Webhooks / real-time sync.** Ingestion today is pull-based, triggered only by a `GET` (§1). A webhook
  listener per platform (where the platform's API offers one) would remove the cold-start latency the first
  `GET` against an empty cache pays, and keep the cache warmer than on-demand sync alone can.
- **A backfill/cron job.** The sync boundary exists at the service/adapter layer (`syncComments`-shaped), but
  no scheduler calls it proactively. Wiring a periodic job (or the webhook above) removes the dependency on a
  human opening a post's comment view to keep that post's cache current.
- **Real per-platform OAuth.** Adapters are stubbed against 1–2 platforms with no live credential flow — the
  seam is real (`PlatformAdapter`, the registry) but the actual token acquisition/refresh per platform is not
  implemented, deliberately out of scope for this pass (`docs/assumptions.md`).
- **Moderation** (hide/report/spam-filter) and **reactions/likes** — both explicitly out of scope; the adapter
  interface was deliberately not generalized to include them (§3) rather than half-built.
- **Cursor-based pagination** once result sets are large enough for offset drift (rows inserted/deleted between
  pages) to matter — a keyset cursor on `(platform_created_at, id)` is the natural upgrade, using the same
  ordering the current indexes already support (`docs/schema.md`).
- **Observability** — no metrics/tracing around sync latency, adapter error rates, or dedupe-hit frequency.
  Worth adding before this became a production endpoint, particularly around the on-demand sync path (§1),
  since that's the one place a slow or failing platform call is directly on the request's critical path.
- **The `GET /v2/comments/:commentId/replies` endpoint** (§6) — revisit if client-side filtering of a large
  post's comment list becomes a real cost.

## 8. A fourth test tier: real HTTP end-to-end

**Context.** Three tiers already existed: unit (fakes), PGlite-backed schema/repository integration, and
Fastify `app.inject()` route integration. None of them binds a real port, boots the real `src/index.ts`
entrypoint as its own process, or talks to a real Postgres over a real network connection — `app.inject()`
dispatches straight into the router in-process, and every DB-touching test uses PGlite (a real engine,
embedded, no network hop).

**Decision.** Added Playwright in `request`-only (API-testing) mode, a new `pnpm test:e2e` script kept
deliberately out of the default gate (`pnpm test` stays fast/external-service-free), spawning the real
`src/index.ts` as its own OS process (`PORT=0`, real env vars) against TASK-13's Docker Compose Postgres — full
rationale, the port-5432 conflict workaround, and the real bug this tier caught on its first run in
[`docs/e2e-testing.md`](e2e-testing.md).

**Rejected alternative: importing `main()`'s logic into the test process instead of spawning it.** Would still
exercise real port binding and real SQL, but not a genuinely separate process re-running `loadEnv()` against
its own environment — spawning is the more literal "does the actual thing boot" proof.

## AI-usage note

This entire project — code, tests, schema, migrations, and every doc including this one — was built using
**Claude Code** (Anthropic's CLI agent) in one long orchestrating session, using a custom project skill
(`.claude/skills/wave-execution/SKILL.md`) written for this take-home specifically. The process, honestly:

1. **Roadmap seeding.** `roadmap/tasks/TASK-1` through `TASK-8` were seeded up front with explicit
   `depends_on` dependencies between them, by the human and Claude Code collaboratively during initial project
   setup, before any wave-based execution began.
2. **Wave computation.** The orchestrating session computed dependency waves from the roadmap frontmatter — a
   wave is every task whose blockers are all `done`. Only Wave 1 (`TASK-1` + `TASK-2`) had genuine fan-out;
   every wave after that turned out to be a single-task wave, since this particular roadmap is mostly a linear
   chain (`TASK-3 → TASK-4 → TASK-5 → TASK-6 → TASK-7 → TASK-8`).
3. **Dispatch.** For each wave, the orchestrator dispatched one fresh, isolated subagent per task (Claude
   Code's `Agent` tool, `general-purpose` type) with a fully self-contained prompt: the task's own Goal and
   Acceptance criteria copied verbatim (not paraphrased), explicit pointers to every already-`done` task's
   decisions the new task had to reconcile against, and an explicit requirement to report back any non-obvious
   design call and its rejected alternative. This reconciliation step mattered concretely more than once —
   e.g. `TASK-3`'s original wording said `platform_comment_id` while the code by then called the same concept
   `externalId`; `TASK-6`'s wording listed a `409` idempotency conflict that `TASK-5`'s actual dedupe design
   (§4/§6 above) doesn't produce.
4. **Independent verification, not trust.** After each subagent returned, the orchestrator independently
   re-ran the full gate (`pnpm format && pnpm lint && pnpm typecheck && pnpm test`) rather than trusting the
   subagent's self-report, read the actual diff/files it produced to verify its claims, and only then flipped
   that task's roadmap `status:` to `done`, added a `## Result` section, and wrote up any structural decision
   the subagent surfaced as a numbered ADR in `docs/decisions/`. This documentation gate is what let each
   subsequent subagent — and this document — build on prior reasoning without the orchestrator re-explaining
   it from memory each time; a subagent's reasoning otherwise dies the moment its own turn ends.
5. **Repeat.** Only after that gate closed for every task in a wave did the orchestrator recompute the next
   wave and dispatch it — `TASK-3 → TASK-4 → TASK-5 → TASK-6`, and then this document (`TASK-7`) is itself one
   of those dispatches: everything synthesized above (all 9 ADRs, `assumptions.md`, `schema.md`, `api.md`) is
   the artifact of that same dispatch/verify/record loop applied to `TASK-3` through `TASK-6`.

**What the AI did, concretely:** wrote all the code (routes, service, adapters, repository, migration), all the
tests, all 9 ADRs, and `assumptions.md`/`schema.md`/`api.md`/this document — under the dispatch-and-verify loop
above, not as unreviewed output.

**What the human did:** supplied the take-home brief and role context, collaborated on the initial roadmap
structure and dependencies before execution began, and — during the wave-execution phase itself — only
kicked off and paced the waves ("start wave 1," "continue to wave 4 when TASK-4 finishes"), without
individually reviewing or confirming each reconciliation before it was made. Every judgment call inside a
wave (the single-tenant scope for `TASK-6`, the error-status mappings, the sync-model reconciliation, and so
on) was made autonomously by the AI — the subagent decided, the orchestrator verified the result rather than
the decision itself, and both were recorded (ADRs, task `## Result` sections) for after-the-fact human review
rather than checked in advance. The human is the one reviewing this record now and submitting the
deliverable — the review is real, but it happens here, not as a gate during execution.

**Past TASK-7 (kept current, not rewritten):** the same dispatch/verify/record loop continued unchanged
through `TASK-9`–`TASK-16` (structured logging, Swagger/OpenAPI, Docker Compose, the Playwright e2e tier,
Husky hooks, CI, and — as its own `origin: followup` task rather than a silent fix — the ambiguous-column bug
TASK-11's e2e tier caught on first contact with real Postgres). `docs/decisions/` now holds 15 ADRs, indexed
in `docs/decisions/README.md`; the count above ("all 9 ADRs") is accurate only as of this document's original
`TASK-7` writing. `TASK-12` (this document's own closing review pass) applied the same loop again — a fresh,
skeptical read of the whole system rather than trusting any prior task's self-report — and is recorded in
`docs/review-notes.md`, including three new followups (`TASK-17`, `TASK-18`, `TASK-19`) it found and did not
silently fix.
