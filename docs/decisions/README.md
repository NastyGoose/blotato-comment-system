# Architecture decisions

Numbered ADRs for structural choices in the comment system — context → decision → alternatives considered →
consequences. This is the granular log; the consolidated narrative for the reviewer lives in
`docs/design-decisions.md` (TASK-7), which summarizes and cross-links these. Task-local, non-structural
choices stay in the owning `roadmap/tasks/TASK-*.md` file's Notes section instead (see the `architecture`
skill).

We hand-write and hand-index these directly rather than using the kit's `adr-alloc.sh` allocator — that
script's remote-tag compare-and-swap and task-clone assumptions are exactly the multi-clone/CI machinery
`docs/reuse-from-claude-kit.md` decided to skip for this scoped take-home.

| ADR | Title | Task |
| --- | --- | --- |
| [0001](0001-platform-extensibility-mechanism.md) | Platform extensibility: `CHECK` constraint, not `ENUM`/lookup table | TASK-3 |
| [0002](0002-denormalized-account-and-platform-with-composite-fks.md) | Denormalize `account_id`/`platform`, pinned with composite FKs | TASK-3 |
| [0003](0003-reply-lifecycle-pending-failed-posted.md) | Reply lifecycle: `pending → posted \| failed` reconciled with a synchronous reply | TASK-3 |
| [0004](0004-threading-self-join-not-separate-table.md) | Threading: self-referencing `parent_comment_id`, not a second table | TASK-3 |
| [0005](0005-soft-delete-stance.md) | Soft-delete via `deleted_at`; nothing hard-deleted by the application | TASK-3 |
| [0006](0006-platform-adapter-boundary.md) | Platform adapter boundary: `AdapterComment` return type, two-tier capability signal, static registry | TASK-4 |
| [0007](0007-on-demand-sync-inside-get.md) | On-demand sync as an internal step inside `getCommentsForPost` | TASK-5 |
| [0008](0008-reply-idempotency-window.md) | Reply idempotency: fixed dedupe window, not concurrency-safe by design | TASK-5 |
| [0009](0009-rest-shape-tenant-resolution-and-error-taxonomy.md) | REST shape: single-tenant resolution, error status taxonomy, no 409, no replies-thread endpoint | TASK-6 |
| [0010](0010-observability-logging-approach.md) | Observability: explicit pino config, redaction, request-id, injected `Logger` port | TASK-9 |
| [0011](0011-docker-compose-postgres-only.md) | Docker Compose provides Postgres only; the app stays uncontainerized | TASK-13 |
| [0012](0012-swagger-dev-only-exposure.md) | Swagger UI/spec registered dev-only, not gated behind `blotato-api-key` | TASK-10 |
| [0013](0013-e2e-tier-bootstrap-and-port-isolation.md) | E2E tier: spawn the real process, isolate the port, encode a found bug rather than mask it | TASK-11 |
| [0014](0014-husky-hooks-scope-and-fail-fast.md) | Husky hooks: repo-wide (no `lint-staged`), and `set -e` to fail fast | TASK-14 |
| [0015](0015-ci-pipeline-e2e-non-blocking.md) | CI: a blocking base gate, a non-blocking e2e job, `format:check` over `format` | TASK-15 |
| [0016](0016-sync-staleness-dedicated-column.md) | Sync staleness tracked via a dedicated `posts.last_synced_at` column | TASK-19 |
| [0017](0017-sync-detected-soft-delete-implementation.md) | Sync-detected soft-delete: a single set-based `UPDATE`, scoped and gated correctly | TASK-17 |
| [0018](0018-exclude-pending-replies-from-listing.md) | `listCommentsForPost` excludes `pending` replies, not just `failed` ones | TASK-18 |
| [0019](0019-kysely-query-builder.md) | Kysely as the query builder, not raw SQL strings or a full ORM | TASK-23 |

## Adding an ADR

Next number is `docs/decisions` count + 1, zero-padded to 4 digits. Add the file (`NNNN-slug.md`, matching
the section headings above) and a row in the table — same change, same commit.
