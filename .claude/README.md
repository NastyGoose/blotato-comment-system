# Claude Code agent kit — portable scaffold

A working `.claude/` directory extracted from a real project and stripped of that project's identity.
It gives you a multi-stage, multi-model task pipeline: an in-repo roadmap as the task tracker, ADRs as
the decision log, one git clone + one port block per task, guard hooks that block unsafe git/merge
operations, a session monitor, and a set of agents, skills and slash commands that drive the whole thing.

Nothing here is specific to the project it came from. Everywhere a project must supply its own value,
the text carries an explicit placeholder.

## What you must replace

| Placeholder | Meaning | Where it appears |
| --- | --- | --- |
| `yourproject` | your product / repo name | script comments, package scope `@yourproject/*`, config filenames |
| `YOURPROJECT_*` | env var prefix read by the session + roadmap tooling | `bin/*.sh`, `hooks/*.sh` |
| `TASK-<N>` | your task-id prefix | roadmap filenames, branch names, commit titles, id regexes |
| `your-org` | your GitHub owner | pipeline contract |
| `<SCREAMING_SNAKE>` slots | project-specific facts the kit cannot guess | `orchestration/WORKFLOW.md`, `rules/core/*`, several skills |

The task-id prefix and the project name are **load-bearing**: `bin/session-common.sh` derives a task id
from the clone directory name, and `bin/roadmap-status.sh` validates ids against a regex. Rename them
together, everywhere, or the tooling stops recognising your clones.

Two more conventions worth knowing before you edit: `apps/web` and `@yourproject/web` are written
concretely throughout as the scaffold's example browser app — substitute your own path rather than
hunting for a placeholder. Each clone reserves a two-port block: `WEB_PORT` for the dev server and
`EXTRA_PORT` for a second long-running local process you define.

## Layout

```
.claude/
  orchestration/WORKFLOW.md   the binding pipeline contract — read this first
  commands/                   /pick-task · /dispatch-task · /fix
  agents/                     implementer · reviewer · verifier · live-verifier · roadmap-runner
  skills/                     load-on-demand process + project skills
  rules/                      path-scoped rules that auto-load for matching files
  hooks/                      PreToolUse/Stop guards (blocks --admin merges, force pushes, pushes to main)
  bin/                        roadmap + ADR + session + port-block tooling, and their selftests
  scripts/                    housekeeping run from Stop hooks
  clone-and-work.sh           clone → branch → install → allocate ports, in one call
  settings.json               hook wiring, permission deny-list, statusline, enabled plugins
```

## What the kit assumes about your repo

These are the scaffold's own design choices, kept intact. Adopting it means either matching them or
editing the scripts:

- **pnpm workspaces + turborepo**, with `pnpm format`, `pnpm lint`, `pnpm typecheck`, `pnpm test` as the gate
- **Biome** for formatting/linting, **vitest** for tests, **Playwright** for browser verification
- **lefthook** for git hooks, **`gh`** for PR operations, **shellcheck** on tracked shell
- a `roadmap/` directory of one markdown file per task, frontmatter as state
- a `docs/decisions/` directory of numbered ADRs
- squash-merge only; `main` always green

## Excluded on purpose

Machine-local runtime state that the tooling regenerates: `.claude/local/` (session slots, tty state,
the port registry), `.claude/settings.local.json`, and the scheduler lock file. The scripts create what
they need on first run.

## Known rough edges

These came across from the source project unchanged, and are noted rather than silently patched:

- `skills/web-verify/SKILL.md` refers to a repo-root `.mcp.json` that pins the Playwright MCP server to
  an isolated profile. That file lives outside `.claude/`, so it is not part of this bundle — you will
  need to write your own if you want browser verification to survive parallel clones.
- `commands/dispatch-task.md` and `commands/fix.md` name concrete model tiers inline, even though both
  declare themselves tier-agnostic. Reconcile them with your own tier map in `orchestration/WORKFLOW.md`.
- The WORKFLOW sentence describing lefthook's pre-push jobs enumerates the source project's hook set;
  check it against your own `lefthook.yml`.

## Verification

The three selftest suites under `bin/` are the kit's own proof, and all three pass in this snapshot:

```bash
bash .claude/bin/sessions-selftest.sh    # session state layer
bash .claude/bin/roadmap-selftest.sh     # concurrent task-id allocation (needs lefthook installed)
bash .claude/bin/adr-selftest.sh         # ADR number reservation + provenance
```

`roadmap-selftest.sh` needs `node_modules/.bin/lefthook` present, and `sessions-selftest.sh` expects an
`apps/` directory to exist for its cwd-independence check; both are repo-shape assumptions, not bugs.
