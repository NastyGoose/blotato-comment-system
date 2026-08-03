---
name: dev-stack
description: Use when running or debugging the local dev stack — bring-up, ports, per-clone port blocks, stale-cache fixes, background-shell cwd gotcha.
---

# Local dev stack — run & debug

## Run it

- **Start:**
  - `pnpm install` — in the scaffold as shipped that is the whole bootstrap: no containers, no
    databases, no external services. Record here whatever else this project actually needs.
  - `pnpm dev` — turbo dev; the web app runs via Vite HMR at `http://localhost:<WEB_PORT>`.
  - One app only: `pnpm --filter @yourproject/web dev`; any other app the same way, via
    `pnpm --filter <PACKAGE_NAME> dev`. A Node/CLI app's `dev` script runs `tsx`, not Vite.
  - If workspace packages export TS source directly (`exports` → `./src/index.ts`, as the scaffold
    assumes), edits to a `packages/<pkg>` library hot-reload in its consumers — no dist to rebuild
    and no stale-build trap. Building to `dist` instead means consumers need a rebuild first; say
    which applies here.
- **Ports:**

  | Service | Port | Notes |
  | --- | --- | --- |
  | web app dev (Vite) | 3000 | `WEB_PORT` — `apps/web/.env` or shell; read via Vite `loadEnv` |
  | `<SECOND_SERVICE>` | 3001 | `EXTRA_PORT` — reserved for a second long-running local process |

  `apps/web` is this scaffold's conventional example of the browser-facing app; rename it to
  whatever the adopting repo calls its own. Env-driven: `WEB_PORT` sets the Vite dev port;
  `EXTRA_PORT` is the second reserved local port, for whatever long-running local process the
  adopting repo defines — drop the row if it has none. No other ports exist.

## Parallel / per-clone stacks (for the orchestrator's clone-per-task model)

A second checkout (a task clone) must run its dev server on its **own** port, or it collides
with the primary one.

- `bash .claude/clone-and-work.sh <branch>` does everything: local `git clone` → new branch →
  `pnpm install` → allocates a 100-port block (`10000 + N×100`; offsets: web app dev `+00` →
  `WEB_PORT`, second service `+01` → `EXTRA_PORT`) → writes the clone's `apps/web/.env`.
- Inside the clone the normal commands just work: `pnpm dev`.
- Registry: `.claude/local/port-registry.json` in the PRIMARY checkout;
  `bash .claude/bin/stack.sh status|free` from there (`allocate` is what the clone script
  calls).
- Teardown: `bash .claude/bin/close-out.sh TASK-<N>` from the primary checkout — it frees the port
  block (killing any live listeners on it) before removing the clone, and refuses to remove a
  clone with any other process still running inside it (`--force` reaps those instead). Manual
  teardown: `bash .claude/bin/stack.sh free <block>` (also kills listeners) → `rm -rf` the clone.

**Portable principle — a second dev server needs a separate checkout.** Two dev servers on the
**same** working tree share Vite caches and dev-server lock files, and the second often refuses
to start against them. Give each clone its own checkout (the clone-per-task model does) and its
own port block.

## Failure modes & fixes

- Lockfile changed on pull → `pnpm install`.
- Vite serving stale modules after big refactors → `rm -rf apps/web/node_modules/.vite` and
  restart.
- "Port is already in use" → another checkout owns it: check `bash .claude/bin/stack.sh status`
  and `lsof -nP -iTCP:<port> -sTCP:LISTEN`; `status` reconciles stale registry entries.
- The app shows only its empty state → usually NOT a bug: it may need `<APP_PRECONDITION>` (seed
  data, a generated input file, a fixture) satisfied before it renders anything (see
  `web-verify`).

## Background command gotcha

A shell started with `run_in_background: true` is a **fresh detached shell at the repo root** —
it does NOT inherit the cwd a foreground shell `cd`'d into. A command that works foreground
(after `cd subdir`) fails backgrounded. In background commands use **absolute paths** and target
the package/dir explicitly (e.g. a `--dir`/`--filter` flag) rather than relying on cwd.
