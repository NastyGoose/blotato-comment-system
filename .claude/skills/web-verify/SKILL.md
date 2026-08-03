---
name: web-verify
description: Use when visually verifying the web app via the Playwright MCP — breakpoints, fixture setup, transient states, screenshots, clone ports.
---

# Visually verifying the web app

`apps/web` below is this scaffold's conventional name for the browser-facing app; substitute the
adopting repo's own path.

## Check the coded paths first

Before hand-driving anything, read `apps/web/e2e/paths/` + `apps/web/e2e/journeys/` — if a
journey covers the flow, run it (`pnpm --filter @yourproject/web test:e2e`) or mirror its steps
via the MCP. Fixture setup lives in a shared helper under `apps/web/e2e/paths/` — the coded form
of the `<APP_PRECONDITION>` incantation the Setup section below documents (the prose stays for
MCP-side manual passes). Uncovered flows worth keeping come back as a drafted path in the
evidence report (the live-verifier's §6 delta).

**Journeys own the app's fixture-data slot** (`<FIXTURE_DATA_FILE>`) — the setup helper
overwrites it, the same slot Setup below fills with the change's own data. Run this check BEFORE
generating that data. If a journey ran after Setup already generated it, regenerate the change's
data before driving the app for the change under review.

## Setup

- Start the app with `pnpm dev` (see `dev-stack`). If the app has no auth — the scaffold's
  example is a local tool with no accounts — there is nothing to log into. If it does, use
  only the credentials the dispatch hands you; never wire one up yourself.
- **The app may need `<APP_PRECONDITION>` to show anything.** Without it, it renders its empty
  state. To verify real rendering, satisfy that precondition first — generate or seed
  `<FIXTURE_DATA_FILE>` against a fixture — and load it. An empty screen usually means "no data",
  not a rendering bug.
- **Under `pnpm dev`, static fixture data is served from `public/`** — vite serves that directory
  at the root, so drop the generated file at `apps/web/public/<FIXTURE_DATA_FILE>` (keep it
  gitignored). If the generator is another workspace package, invoke it with **absolute paths**:
  `pnpm --filter` runs the script with that package as its cwd, so a relative output path writes
  under the wrong package and an omitted input path reads the wrong directory.
- **In a task clone**, the app runs on the **clone's own port**, not the primary one — read
  `WEB_PORT` from the clone's `apps/web/.env`; drive `http://localhost:<WEB_PORT>`, never the
  primary `:3000`. Never drive the primary checkout's port from a clone.

## Playwright MCP mechanics (portable)

- `browser_resize` to this project's breakpoints (the scaffold ships 375 / 768 / 1280 — replace them with
  whatever the UI actually defines), `browser_navigate`, then a
  **viewport** `browser_take_screenshot` — **not `fullPage`** (fullPage misplaces
  `fixed`-positioned elements).
- **Screenshots need an absolute path under the MCP's allowed root** (the primary checkout's
  `.claude-tmp/verify-screenshots/` — build the absolute path from the checkout root; create if
  missing; gitignored; the Stop hook empties it) — even when verifying a clone. A path outside
  the allowed root is rejected; a bare relative name lands nowhere findable. Clean them up
  before committing.
- The MCP also writes console logs and page snapshots into `.playwright-mcp/` in its cwd on its
  own — this project's `.mcp.json` config launches it without an `--output-dir` flag, so it
  defaults there; a separate concern from profile isolation. It is gitignored and the Stop hook
  empties it; leave it alone.
- **Snapshot first, then act.** Click/type/screenshot take the element reference from a
  `browser_snapshot` (arg name may be `target` or `ref` depending on the MCP build — check).
- **The repo's root `.mcp.json` is the sole source of the `playwright` MCP server** — this project
  config launches it, not the plugin, whose own copy is disabled in `.claude/settings.json` so two
  servers (one isolated, one not) never coexist under different tool-name namespaces. It launches
  with `--isolated` (profile kept in memory, never written to disk), which is why two sessions in
  different clones no longer collide over a shared on-disk profile.
- The repo commits `enabledMcpjsonServers: ["playwright"]` in `.claude/settings.json` so an
  already-trusted checkout auto-approves the server with no click — LIVE-VERIFY's tools resolve
  from the orchestrating session's own (normally the primary checkout's) trusted context, not a
  task clone's unopened one. Only a directory tree Claude Code has never been trusted in at all
  still needs a one-time interactive `claude` approval (`claude mcp list` shows `⏸ Pending
  approval` until then) — standard behavior for any repo shipping a project `.mcp.json`, and a
  real trust boundary (a malicious `.mcp.json` from a compromised fork/clone could run arbitrary
  commands), not a recurrence of the collision bug.

## Stale console errors (gotcha)

A long-running dev server's hot-reload channel can be unreachable from the host browser, so
reading **all** console messages **replays old compile/refresh errors** from earlier source
states — imports the live file no longer has, routes you never visited. Read
**current-page-only** console messages and trust a clean fresh build; don't chase the stale
ones as real bugs.

## Verifying transient / loading states

When a change adds or fixes a loading or parsing state (e.g. a data fetch, or an expensive
client-side compute), **validate the transient state, not just the final screen**: it must render
AND shape-match the loaded view — a mismatched placeholder just relocates the flicker. Local loads
resolve fast, so the state may vanish before you can capture it: hold it by throttling the network
(via CDP) and triggering a **client-side** action (click a link, not a fresh page load),
screenshot during the wait, compare to the loaded view.

## Data-level check (no browser)

To prove producer-side behavior without the browser, skip pixels: run the generator against a
fixture and assert on the data it emits — parse it with the project's own schemas and check the
exact values. Where the browser would only echo back what the data already says, the data-level
assertion is the stronger evidence; keep the browser for layout, interaction, and rendering claims.
