#!/usr/bin/env bash
# Stop-hook cleanup: empty the dirs live-verify writes into — our screenshot dir,
# `.playwright-mcp/` (the Playwright MCP creates it in its cwd for console logs
# and page snapshots, since the repo's `.mcp.json` launches it without an
# `--output-dir` flag), and `apps/web/e2e/.output/playwright-report/` (Playwright's
# HTML trace-viewer report, a multi-megabyte per-clone artifact that live-verify
# regenerates every run). `apps/web` is this scaffold's example location for a
# browser-facing app — if yours lives elsewhere, change that suffix and the matching
# case arm below together. Leaves `.output/test-results/` alone — that's where
# per-journey trace.zip files live for failure debugging.
# Deliberately never fails (hooks must not block a session) and never rm -rf's an
# unverified path.
set -u
ROOT="${CLAUDE_PROJECT_DIR:-$(pwd)}"

for suffix in .claude-tmp/verify-screenshots .playwright-mcp apps/web/e2e/.output/playwright-report; do
  DIR="$ROOT/$suffix"
  case "$DIR" in
    */.claude-tmp/verify-screenshots | */.playwright-mcp | */apps/web/e2e/.output/playwright-report) ;;
    *) continue ;;
  esac
  [ -d "$DIR" ] || continue
  find "$DIR" -type f -delete 2>/dev/null
done
exit 0
