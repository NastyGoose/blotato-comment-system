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

## Adding an ADR

Next number is `docs/decisions` count + 1, zero-padded to 4 digits. Add the file (`NNNN-slug.md`, matching
the section headings above) and a row in the table — same change, same commit.
