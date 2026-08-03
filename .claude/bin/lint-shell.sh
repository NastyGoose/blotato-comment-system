#!/usr/bin/env bash
#
# lint-shell.sh — shellcheck every tracked shell script. The single runner turbo's
# //#lint:shell task, lefthook, and CI all share.
#
#   lint-shell.sh   # shellcheck git-tracked *.sh at default severity
#
# A missing shellcheck is a hard failure, never a silent skip — same precedent as
# roadmap-status.sh hard-requiring shlock. Runs at default severity, not -S warning:
# SC2086 (unquoted expansion) is an info-level finding, and a raised threshold would drop it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

die() {
  echo "✗ $*" >&2
  exit 1
}

command -v shellcheck >/dev/null 2>&1 ||
  die "shellcheck not found — install it: macOS 'brew install shellcheck', Debian/Ubuntu 'apt-get install shellcheck'"

FILES=()
while IFS= read -r -d '' f; do FILES+=("$f"); done < <(git ls-files -z -- '*.sh')
((${#FILES[@]})) || die "git ls-files -- '*.sh' matched nothing — the gate has no tracked shell scripts to lint"

echo "→ shellcheck $(shellcheck --version | awk '/^version:/ { print $2 }') — ${#FILES[@]} tracked script(s)"

if shellcheck -- "${FILES[@]}"; then
  echo "✓ shellcheck clean — ${#FILES[@]} tracked script(s)"
else
  echo "✗ shellcheck reported findings in one or more of the ${#FILES[@]} tracked script(s) — see its output" >&2
  exit 1
fi
