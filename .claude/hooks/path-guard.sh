#!/usr/bin/env bash
# PreToolUse guard for Edit/Write. Blocks writes whose file_path matches the ERE in $1;
# with --invert as the first argument, blocks writes that do NOT match (allowlist mode).
# The final argument is the reason shown back to the model. A block is a contract
# boundary — stop and report; do not rewrite the file through Bash instead.
set -u
INVERT=0
if [ "${1:-}" = "--invert" ]; then INVERT=1; shift; fi
PATTERN="${1:?pattern required}"
REASON="${2:-path is off-limits for this agent}"
FILE="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null)"
[ -z "$FILE" ] && exit 0
MATCHED=0
printf '%s' "$FILE" | grep -qE "$PATTERN" && MATCHED=1
if [ "$MATCHED" -ne "$INVERT" ]; then
  echo "BLOCKED by .claude/hooks/path-guard.sh: $REASON (path: $FILE)" >&2
  exit 2
fi
exit 0
