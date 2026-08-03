#!/usr/bin/env bash
#
# test-budget.sh — lease-counting wrapper around `turbo run test`. Root `pnpm test` goes through
# this so concurrent sessions on the same machine share the CPU budget instead of each assuming
# it owns every core.
#
#   test-budget.sh [args...]   # forwarded verbatim to `turbo run test`
#
# A solo run runs turbo completely unmodified — no env var, no --concurrency — so today's
# behavior is preserved by construction. Only once a second concurrent run is detected does this
# serialize turbo's own package fan-out and export YOURPROJECT_TEST_MAX_WORKERS for the vitest configs
# to read (see turbo.json's globalPassThroughEnv).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TURBO_BIN="$ROOT/node_modules/.bin/turbo"

# Not under .claude/local/: that directory is gitignored and primary-checkout-only (the port
# registry stays there), and a clone's origin is rewritten to the GitHub URL — so a clone has no
# way to resolve the primary's path. The lease dir has to live at a machine-global path instead.
LEASE_DIR="${YOURPROJECT_TEST_LEASE_DIR:-${TMPDIR:-/tmp}/yourproject-test-leases}"
mkdir -p "$LEASE_DIR"

if [[ ! -O "$LEASE_DIR" ]]; then
  # Only reachable when TMPDIR is unset and this falls back to the world-writable /tmp: an
  # existing dir owned by someone else could be pre-seeded with live-pid leases to pin every run
  # on the box to a throttled maxWorkers, so an untrusted dir is not used at all.
  unset YOURPROJECT_TEST_MAX_WORKERS
  "$TURBO_BIN" run test "$@"
  exit
fi
chmod 700 "$LEASE_DIR"

LEASE_FILE="$LEASE_DIR/$$.lease"
touch "$LEASE_FILE"
trap 'rm -f "$LEASE_FILE"' EXIT INT TERM HUP

LEASE_MAX_AGE_MINS=60

active=0
for lease in "$LEASE_DIR"/*.lease; do
  [[ -e "$lease" ]] || continue
  pid="${lease##*/}"
  pid="${pid%.lease}"

  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$lease"
    continue
  fi

  # A live pid alone isn't evidence: pids get recycled, and on a busy machine the wraparound can
  # come around in minutes, so a leaked lease's pid may already name an unrelated process.
  cmd="$(ps -o command= -p "$pid" 2>/dev/null)" || cmd=""
  if [[ "$cmd" != *test-budget.sh* ]]; then
    rm -f "$lease"
    continue
  fi

  # find -mmin, not stat -f/-c (their flags aren't portable), and only a backstop for a
  # SIGKILLed run's lingering zombie, which still passes both checks above. Any result that can't
  # be evaluated keeps the lease: wrongly pruning a live run under-throttles it, the exact failure
  # this script exists to prevent.
  if [[ -n "$(find "$lease" -mmin "+$LEASE_MAX_AGE_MINS" 2>/dev/null)" ]]; then
    rm -f "$lease"
    continue
  fi

  active=$((active + 1))
done

if ((active <= 1)); then
  unset YOURPROJECT_TEST_MAX_WORKERS
  "$TURBO_BIN" run test "$@"
  exit
fi

cores="$(sysctl -n hw.logicalcpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
workers=$((cores / active))
((workers < 2)) && workers=2
((workers > cores)) && workers=$cores

# The two knobs multiply, not add: turbo running N packages concurrently, each spawning up to
# maxWorkers forks, is N x maxWorkers processes. Pinning concurrency to 1 makes maxWorkers the
# whole ceiling instead of a factor of it — nearly free, since the long pole (whichever package
# owns the heaviest integration suite) runs alone anyway and keeps its full share either way.
export YOURPROJECT_TEST_MAX_WORKERS="$workers"
echo "→ test budget: $active active runs, $cores cores → turbo --concurrency=1 (one package at a time), vitest maxWorkers=$workers per task (up to $((workers + 1)) processes per run: $workers workers + 1 coordinator)" >&2

"$TURBO_BIN" run test --concurrency=1 "$@"
