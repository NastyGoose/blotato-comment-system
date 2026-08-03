#!/usr/bin/env bash
#
# session-statusline.sh — render this session's monitor identity inside the session itself,
# so arriving at a terminal tab confirms which one it is.
#
# Claude Code cancels an in-flight status line when a new update triggers, so this stays at one
# file read with no subprocess fan-out.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# CLAUDE_PROJECT_DIR is set for a status line, but anchoring to this script's own repo costs nothing
# and removes the `.`-relative fallback in session-common.sh as a way to read the wrong directory.
YOURPROJECT_SESSIONS_DIR="${YOURPROJECT_SESSIONS_DIR:-$SELF_DIR/../local/sessions}"
export YOURPROJECT_SESSIONS_DIR
# shellcheck source=/dev/null
. "$SELF_DIR/session-common.sh" 2>/dev/null || { printf 'T? · no state\n'; exit 0; }

cat >/dev/null 2>&1 || true

tty_name="${YOURPROJECT_FORCE_TTY-$(resolve_tty)}"
if [[ -z "$tty_name" || ! -f "$(state_file_for "$tty_name")" ]]; then
  printf 'T? · %s · no state yet\n' "${tty_name:-no tty}"
  exit 0
fi

slot="$(read_state_field "$tty_name" .slot)"
task="$(read_state_field "$tty_name" .task)"
state="$(read_state_field "$tty_name" .state)"
since_epoch="$(read_state_field "$tty_name" .since_epoch)"

age=""
if [[ -n "$since_epoch" && "$since_epoch" != "0" ]]; then
  secs=$(($(date +%s) - since_epoch))
  if ((secs < 60)); then age="${secs}s"; else age="$((secs / 60))m"; fi
fi

printf 'T%s · %s · %s%s\n' "$(slot_label "$slot")" "${task:-no task}" "${state:-unknown}" "${age:+ $age}"
exit 0
