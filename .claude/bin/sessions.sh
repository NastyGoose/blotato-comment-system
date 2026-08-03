#!/usr/bin/env bash
#
# sessions.sh — live view of every concurrent Claude Code session in this project.
#
#   sessions.sh              # watch, refreshing every 2s
#   sessions.sh --once       # print one snapshot and exit
#   sessions.sh --interval 5 # watch at a different cadence
#   sessions.sh --exclude    # mark this terminal a non-worker; hides its row, frees its slot
#   sessions.sh --include    # reverse --exclude
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# A human runs this from an arbitrary cwd with CLAUDE_PROJECT_DIR unset, where session-common.sh
# would fall back to `.` and read an empty directory — anchor it to the repo this script lives in
# instead. Assigned, not overridden, so an explicit YOURPROJECT_SESSIONS_DIR still wins.
YOURPROJECT_SESSIONS_DIR="${YOURPROJECT_SESSIONS_DIR:-$ROOT/.claude/local/sessions}"
export YOURPROJECT_SESSIONS_DIR
YOURPROJECT_ROADMAP_DIR="${YOURPROJECT_ROADMAP_DIR:-$ROOT/roadmap/tasks}"
export YOURPROJECT_ROADMAP_DIR
YOURPROJECT_PROJECT_ROOT="${YOURPROJECT_PROJECT_ROOT:-$ROOT}"
export YOURPROJECT_PROJECT_ROOT
# shellcheck source=/dev/null
. "$ROOT/.claude/bin/session-common.sh"

INTERVAL=2
ONCE=0
ACTION=""
while (($#)); do
  case "$1" in
    --once) ONCE=1 ;;
    --watch) ONCE=0 ;;
    --exclude) ACTION=exclude ;;
    --include) ACTION=include ;;
    --interval)
      shift
      INTERVAL="${1:-2}"
      ;;
    -h | --help)
      sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      printf 'unknown argument: %s\n' "$1" >&2
      exit 1
      ;;
  esac
  shift
done

if [[ -n "$ACTION" ]]; then
  # Same override the hook and status line already honor, for the self-test — a real invocation
  # always resolves its own tty via the ancestor walk.
  tty_name="${YOURPROJECT_FORCE_TTY-$(resolve_tty "$$")}"
  [[ -n "$tty_name" ]] || { printf 'could not resolve this terminal'\''s tty\n' >&2; exit 1; }
  if [[ "$ACTION" == exclude ]]; then
    if set_excluded "$tty_name"; then
      free_slot "$tty_name"
      printf 'excluded %s from the session monitor\n' "$tty_name"
    else
      printf 'could not exclude %s: failed to write the marker\n' "$tty_name" >&2
      exit 1
    fi
  else
    clear_excluded "$tty_name"
    # The freed slot may already have been handed to another tab while this one was excluded —
    # alloc_slot gets a fresh number rather than assuming the old one is still free, and the state
    # file (what render() actually trusts) is patched to match so the row is right immediately,
    # not just after this tty's next hook event.
    new_slot="$(alloc_slot "$tty_name")"
    state_file="$(state_file_for "$tty_name")"
    if [[ -n "$new_slot" && -f "$state_file" ]]; then
      jq --argjson s "$new_slot" '.slot = $s' "$state_file" >"$state_file.tmp.$$" 2>/dev/null &&
        mv -f "$state_file.tmp.$$" "$state_file" 2>/dev/null
      rm -f "$state_file.tmp.$$" 2>/dev/null
    fi
    printf 'included %s in the session monitor\n' "$tty_name"
  fi
  exit 0
fi

# An interval `sleep` rejects makes every iteration fail instantly, and `clear` hides the error —
# the watch loop just burns a core.
if [[ ! "$INTERVAL" =~ ^[0-9]+(\.[0-9]+)?$ || ! "$INTERVAL" =~ [1-9] ]]; then
  printf 'interval must be a positive number, got: %s\n' "$INTERVAL" >&2
  exit 1
fi

# A live list can be non-empty yet incomplete: one unmatched launcher, or an lsof that fails for a
# single pid. Pruning only after this many consecutive misses (~6s at the default interval) outlasts
# any such hiccup, and a session blocked on AskUserQuestion fires no hook that would rebuild its
# state file — a wrongful prune loses its row until the human happens to touch that tab.
PRUNE_MISSES=3

miss_file_for() {
  printf '%s/.miss-%s\n' "$SESSIONS_DIR" "${1//\//-}"
}

fmt_age() {
  local secs="$1"
  if ((secs < 60)); then
    printf '%ds' "$secs"
  elif ((secs < 3600)); then
    printf '%dm%02ds' $((secs / 60)) $((secs % 60))
  else
    printf '%dh%02dm' $((secs / 3600)) $(((secs % 3600) / 60))
  fi
}

# While blocked, the last non-sidechain entry is an assistant tool_use named AskUserQuestion with
# no tool_result after it; answering appends that tool_result. tail -c can slice mid-line —
# `fromjson? // empty` already drops a sliced line on its own, so the `tail -n +2` below is
# belt-and-braces rather than load-bearing: it keeps the first line out of the parse entirely.
_scan_transcript_waiting() {
  tail -c 200000 "$1" 2>/dev/null | tail -n +2 |
    jq -r -R -s '
      split("\n")
      | map(fromjson? // empty)
      | map(select(.isSidechain != true))
      | map(select(.type == "assistant" or .type == "user"))
      | last
      | if . == null then "0"
        elif .type == "assistant"
          and (((.message.content // []) | type) == "array")
          and ((((.message.content // []))
                | map(select(.type == "tool_use" and .name == "AskUserQuestion"))
                | length) > 0)
        then "1" else "0" end' 2>/dev/null
}

# AskUserQuestion never ends the turn, so NO hook fires while a session sits blocked on one — no
# Stop, no Notification, nothing at all, for however long it stays blocked. The transcript is the
# only witness, which makes this the authoritative waiting detector rather than a fallback.
transcript_waiting() {
  local result
  result="$(cached_scan "$1" scan _scan_transcript_waiting)"
  [[ -n "$result" ]] || result=0
  printf '%s\n' "$result"
}

render() {
  local now marker
  now="$(date +%s)"

  printf '  #  TTY      TASK    STATE     FOR      WHY\n'

  local live prune=1
  live="$(live_ttys)" || prune=0
  # An empty list means liveness could not be determined this pass — lsof denied, absent or slow, an
  # unmatched launcher — not that nothing is alive. Pruning on it destroys every session's state and
  # frees every slot in one refresh, so absence of evidence never prunes.
  [[ -n "$live" ]] || prune=0

  # Rows are buffered rather than piped straight into `sort` so excluded_count — set inside the
  # loop — survives it: bash forks the left side of a pipeline, and a fork can't hand a variable
  # back to this function.
  local rows="" excluded_count=0
  for f in "$SESSIONS_DIR"/*.json; do
    [[ -f "$f" ]] || continue
    [[ "$(basename "$f")" == "slots.json" ]] && continue

    local tty_name slot task state why since_epoch age transcript q_mtime miss_file misses
    tty_name="$(jq -r '.tty // empty' "$f" 2>/dev/null)"
    if [[ -z "$tty_name" ]]; then
      # Unparseable, so it can never be rendered; skipping it leaves a ghost whose slots.json entry
      # leaks forever. Same evidence rule as the prune below.
      ((prune)) && rm -f "$f" 2>/dev/null
      continue
    fi

    # A state file whose session is gone is stale by definition: prune it and release its slot so
    # the number can be handed to a new tab. The transcript's scan cache dies with it — nothing
    # else ever removes those. The counter is only ever touched inside this liveness-known branch:
    # were an unknown-liveness pass to count as a miss, three of them in a row would walk every
    # session to the threshold and delete them all, which is what the gate above exists to prevent.
    if ((prune)); then
      miss_file="$(miss_file_for "$tty_name")"
      if printf '%s\n' "$live" | grep -qxF "$tty_name"; then
        rm -f "$miss_file" 2>/dev/null
      else
        misses="$(cat "$miss_file" 2>/dev/null)"
        [[ "$misses" =~ ^[0-9]+$ ]] || misses=0
        misses=$((misses + 1))
        if ((misses >= PRUNE_MISSES)); then
          transcript="$(jq -r '.transcript // empty' "$f" 2>/dev/null)"
          [[ -n "$transcript" ]] && rm -f "$SESSIONS_DIR/.scan-${transcript##*/}" \
            "$SESSIONS_DIR/.taskscan-${transcript##*/}" 2>/dev/null
          rm -f "$f" "$miss_file" 2>/dev/null
          free_slot "$tty_name"
          clear_excluded "$tty_name"
          continue
        fi
        printf '%s\n' "$misses" >"$miss_file" 2>/dev/null
      fi
    fi

    # An excluded tty is still live — the prune branch above runs for it exactly as for any
    # worker — it just never gets a row, and the slot it no longer holds was freed at exclude time.
    if is_excluded "$tty_name"; then
      excluded_count=$((excluded_count + 1))
      continue
    fi

    slot="$(jq -r '.slot // 0' "$f" 2>/dev/null)"
    state="$(jq -r '.state // "unknown"' "$f" 2>/dev/null)"
    why="$(jq -r '.why // empty' "$f" 2>/dev/null)"
    since_epoch="$(jq -r '.since_epoch // 0' "$f" 2>/dev/null)"
    transcript="$(jq -r '.transcript // empty' "$f" 2>/dev/null)"
    # The table trusts the transcript, resolved fresh every refresh, rather than the hook's stored
    # `.task`: a session mid-turn has fired no event that would have populated that field yet.
    task="$(resolve_task "$transcript")"

    # Only states that could be masking a blocked session are worth scanning: a session the hooks
    # already report as waiting or idle has nothing to correct.
    if [[ "$state" == "working" || "$state" == "unknown" ]]; then
      if [[ -n "$transcript" && "$(transcript_waiting "$transcript")" == "1" ]]; then
        state=waiting
        why="asked a question"
        # The hook's `since` refers to the state the transcript just overrode, so it would report
        # how long the session has been "working" — misleading for a question. The transcript's
        # own mtime is when the question was actually raised.
        q_mtime="$(stat -f %m "$transcript" 2>/dev/null)"
        [[ -n "$q_mtime" ]] && since_epoch="$q_mtime"
      fi
    fi

    age=$((now - since_epoch))

    # The marker is never a blank: `sort` and `awk` ignore leading whitespace, so a space here
    # would shift every field left by one and the sort key would land on the wrong column.
    case "$state" in
      waiting | idle) marker='!' ;;
      *) marker='·' ;;
    esac

    rows+="$(printf '%s %-2s %-8s %-7s %-9s %-8s %s\n' \
      "$marker" "$slot" "$tty_name" "${task:-?}" "$state" "$(fmt_age "$age")" "${why:--}")"$'\n'
  done
  printf '%s' "$rows" | sort -k2 -n

  # Sessions that have not fired a hook yet (a tab open before the hooks were installed) exist in
  # ps but nowhere on disk; reporting them as unknown is the difference between an incomplete view
  # and a silently wrong one. A freshly opened terminal that was excluded before its first hook
  # lands here too — with no state file to carry the marker's effect, it has to be filtered here.
  local t
  for t in $live; do
    [[ -f "$(state_file_for "$t")" ]] && continue
    if is_excluded "$t"; then
      excluded_count=$((excluded_count + 1))
      continue
    fi
    printf '%s %-2s %-8s %-7s %-9s %-8s %s\n' \
      '?' '?' "$t" '?' 'unknown' '-' 'no hooks yet'
  done

  # A marker with no backing state file is never visited by the state-file prune loop above, so it
  # would otherwise outlive the tty forever — and macOS recycles ttyNNN device names, so a stale
  # marker silently hides an unrelated future session. Mirrors the state-file prune's own
  # consecutive-miss gate: liveness has to be known, and one bad `ps`/`lsof` pass can't be fatal.
  if ((prune)); then
    local mf marker_tty marker_miss_file marker_misses
    for mf in "$SESSIONS_DIR"/.exclude-*; do
      [[ -f "$mf" ]] || continue
      marker_tty="$(basename "$mf")"
      marker_tty="${marker_tty#.exclude-}"
      [[ -f "$(state_file_for "$marker_tty")" ]] && continue
      marker_miss_file="$(miss_file_for "$marker_tty")"
      if printf '%s\n' "$live" | grep -qxF "$marker_tty"; then
        rm -f "$marker_miss_file" 2>/dev/null
      else
        marker_misses="$(cat "$marker_miss_file" 2>/dev/null)"
        [[ "$marker_misses" =~ ^[0-9]+$ ]] || marker_misses=0
        marker_misses=$((marker_misses + 1))
        if ((marker_misses >= PRUNE_MISSES)); then
          rm -f "$mf" "$marker_miss_file" 2>/dev/null
        else
          printf '%s\n' "$marker_misses" >"$marker_miss_file" 2>/dev/null
        fi
      fi
    done
  fi

  # A hidden row must never be a silent disappearance — say what was omitted, or say nothing.
  if ((excluded_count > 0)); then
    if ((excluded_count == 1)); then
      printf '\n  1 session excluded (picker)\n'
    else
      printf '\n  %d sessions excluded (picker)\n' "$excluded_count"
    fi
  fi
}

if ((ONCE)); then
  render
  exit 0
fi

while :; do
  output="$(render)"
  clear
  printf '%s\n' "$output"
  printf '\n  refreshed %s — every %ss, ctrl-c to exit\n' "$(date +%H:%M:%S)" "$INTERVAL"
  sleep "$INTERVAL"
done
