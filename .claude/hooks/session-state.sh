#!/usr/bin/env bash
#
# session-state.sh — record this session's state for the concurrent session monitor.
#
# Runs inside every working session, so it is written to be incapable of disrupting one: no `set -e`,
# every failure swallowed, and an unconditional `exit 0` at the end. Exit code 2 from a Stop hook
# would prevent Claude from stopping — this script must never produce it.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$SELF_DIR/../bin/session-common.sh" 2>/dev/null || exit 0

now_epoch() { date +%s; }
now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# iso_at <epoch> — the ISO string for a past epoch, for a row whose clock is backdated to when it
# was last confirmed rather than to now. BSD `date -r`, matching the `stat -f` precedent in
# session-common.sh; falls back to now_iso if the epoch is somehow unusable.
iso_at() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || now_iso; }

# count_running_agents <payload> — number of background_tasks entries with status "running". A
# snapshot on this one payload, not a running counter (measured against real Stop payloads).
count_running_agents() {
  local payload="$1" n
  n="$(printf '%s' "$payload" |
    jq '[.background_tasks // [] | .[] | select(.status == "running")] | length' 2>/dev/null)"
  case "$n" in
    '' | *[!0-9]*) n=0 ;;
  esac
  printf '%s' "$n"
}

subagent_why() {
  if [[ "$1" -eq 1 ]]; then
    printf '1 subagent running'
  else
    printf '%s subagents running' "$1"
  fi
}

subagent_quiet_why() {
  if [[ "$1" -eq 1 ]]; then
    printf '1 subagent went quiet'
  else
    printf '%s subagents went quiet' "$1"
  fi
}

# `updated_epoch`, not `since_epoch`: since_epoch dates from the UserPromptSubmit that began the turn, so a
# session that worked for an hour before dispatching would age out the moment it dispatched. updated_epoch is
# stamped by every state-writing path and frozen by the held idle_prompt's own early return, which makes it
# exactly "how long this count has gone unconfirmed". The 1800s default is meant to sit well above the longest
# background subagent a healthy dispatch produces — no healthy agent reaches it, and the wedge is bounded to
# half an hour instead of forever. Time your own longest dispatch and retune the default if it lands anywhere
# near this bound.
held_beyond_bound() {
  local prev_updated bound now
  prev_updated="$(read_state_field "$1" .updated_epoch)"
  # `0?*` (a zero followed by at least one more character) rejects a zero-padded value like `0600`
  # while still allowing a bare `0`: bash arithmetic reads a leading-zero integer as octal, which
  # would silently shrink the bound (0600 -> 384) instead of rejecting it.
  case "$prev_updated" in '' | *[!0-9]* | 0?*) return 1 ;; esac
  bound="${YOURPROJECT_SUBAGENT_HOLD_MAX_SECS:-1800}"
  case "$bound" in '' | *[!0-9]* | 0?*) bound=1800 ;; esac
  now="$(now_epoch)"
  case "$now" in '' | *[!0-9]*) return 1 ;; esac
  # 2>/dev/null is deliberate: a pathologically wide integer from a corrupted state file makes
  # bash's arithmetic emit an error, and this hook must never put a line on a live session's
  # stderr. It still fails safe — a caught error means status 1, so the row stays held.
  ((now - prev_updated >= bound)) 2>/dev/null || return 1
  # The confirmed-at epoch, not just a boolean: the release needs it as the row's true "since" clock.
  printf '%s' "$prev_updated"
}

main() {
  local payload event tty_name slot session_id transcript state why
  local prev_state prev_since prev_since_epoch prev_task prev_running_agents since since_epoch task
  local last_msg notif_type trimmed notify_cmd running_agents quiet_since_epoch

  payload="$(cat)" || return 0
  event="$(printf '%s' "$payload" | jq -r '.hook_event_name // empty' 2>/dev/null)"
  [[ -n "$event" ]] || return 0

  tty_name="${YOURPROJECT_FORCE_TTY-$(resolve_tty)}"
  [[ -n "$tty_name" ]] || return 0

  session_id="$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null)"
  transcript="$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)"

  # The slot is deliberately kept: `/clear` fires SessionEnd and then SessionStart on the same tty,
  # so releasing it here hands the returning tab whatever the lowest free number now is and the
  # sticky per-tab numbering is lost. The monitor's prune is the sole releaser — a tty with no live
  # process is the only condition that actually means the tab is gone.
  if [[ "$event" == "SessionEnd" ]]; then
    rm -f "$(state_file_for "$tty_name")" 2>/dev/null
    return 0
  fi

  # Structured "were subagents running", overwritten by whichever branch below actually knows
  # a count — including the ageing release, which recovers it from the held row rather than a
  # fresh payload; every other branch leaves it at 0 so the field can never go stale against `why`.
  running_agents=0
  # Set only by the ageing release, to the epoch the held count was last confirmed — see the
  # `since` three-way choice below for why this is the row's clock rather than "now" or "unchanged".
  quiet_since_epoch=""

  case "$event" in
    SessionStart)
      state=idle
      why="session started"
      ;;
    UserPromptSubmit)
      state=working
      why=""
      ;;
    Notification)
      notif_type="$(printf '%s' "$payload" | jq -r '.notification_type // empty' 2>/dev/null)"
      case "$notif_type" in
        # A permission request genuinely needs the human regardless of subagent activity.
        permission_prompt)
          state=waiting
          why="needs input"
          ;;
        idle_prompt)
          # idle_prompt fires ~60s after a turn ends and says nothing on its own about whether
          # work is in flight — a session that dispatches background subagents ends its turn
          # immediately, so an unconditional flip to waiting clobbers the correct working state
          # the Stop branch just wrote. Prefer the payload's own background_tasks when present;
          # when it's absent, fall back to the stored state rather than guess.
          if printf '%s' "$payload" | jq -e 'has("background_tasks")' >/dev/null 2>&1; then
            running_agents="$(count_running_agents "$payload")"
            if [[ "$running_agents" -gt 0 ]]; then
              state=working
              why="$(subagent_why "$running_agents")"
            else
              state=waiting
              why="needs input"
            fi
          else
            prev_state="$(read_state_field "$tty_name" .state)"
            # A state file written before the running_agents field existed has no such field at all;
            # read_state_field then returns empty, which the arithmetic test below treats as 0. Until
            # this session's next Stop or SubagentStop supplies the field, a session that already ended
            # its turn with background subagents in flight can sit in that gap for minutes — and one
            # idle_prompt arriving during it still reproduces the old "needs input" mislabel once.
            prev_running_agents="$(read_state_field "$tty_name" .running_agents)"
            case "$prev_running_agents" in
              '' | *[!0-9]*) prev_running_agents=0 ;;
            esac
            # `waiting` with a non-zero count is a combination only the ageing release below writes — every
            # other path that reaches `waiting` zeroes the field. Re-deriving it would replace "went quiet"
            # with the generic "needs input" 60s later and erase the one signal that says this session went
            # quiet.
            if [[ "$prev_state" == "waiting" && "$prev_running_agents" -gt 0 ]]; then
              return 0
            fi
            if [[ "$prev_state" == "working" && "$prev_running_agents" -gt 0 ]]; then
              quiet_since_epoch="$(held_beyond_bound "$tty_name")" || return 0
              state=waiting
              why="$(subagent_quiet_why "$prev_running_agents")"
              running_agents="$prev_running_agents"
            else
              state=waiting
              why="needs input"
            fi
          fi
          ;;
        # Anything else (auth_success and friends) reports nothing about whether the human is
        # needed, so the current state stands rather than being overwritten with a guess.
        *) return 0 ;;
      esac
      ;;
    SubagentStop)
      # A `waiting` session outranks subagent bookkeeping: an unanswered permission prompt or
      # question is still on screen regardless of what a background subagent just did, and
      # nothing else will move the row back once the clock resets (the parent is blocked, so no
      # `Stop` fires, and `idle_prompt` only reads the stored state back). Leave state, why, and
      # since untouched.
      [[ "$(read_state_field "$tty_name" .state)" == "waiting" ]] && return 0

      # An absent background_tasks field says nothing about whether agents are still running —
      # the idle_prompt branch above guards this same ambiguity with the same `has()` check. Treat
      # "field missing" as "unknown", not "zero", and leave the stored state alone.
      printf '%s' "$payload" | jq -e 'has("background_tasks")' >/dev/null 2>&1 || return 0

      # Otherwise, always leaves the session working, never `turn ended` — a synchronous
      # subagent's death leaves the parent mid-turn, a background one's means the parent is about
      # to be re-invoked, and either way the parent's own Stop writes the authoritative
      # end-of-turn state moments later. This is the release mechanism: once running_agents is 0
      # here, the idle_prompt hold above lapses on the next Notification.
      running_agents="$(count_running_agents "$payload")"
      state=working
      if [[ "$running_agents" -gt 0 ]]; then
        why="$(subagent_why "$running_agents")"
      else
        why=""
      fi
      ;;
    Stop)
      # A subagent that emits its own SubagentStop releases the hold there. One that dies silently
      # — no SubagentStop at all — leaves the row held until the session's next Stop reads a fresh
      # background_tasks snapshot here, which may never come if the parent is itself stuck.
      running_agents="$(count_running_agents "$payload")"
      if [[ "$running_agents" -gt 0 ]]; then
        state=working
        why="$(subagent_why "$running_agents")"
      else
        last_msg="$(printf '%s' "$payload" | jq -r '.last_assistant_message // empty' 2>/dev/null)"
        trimmed="${last_msg%"${last_msg##*[![:space:]]}"}"
        if [[ "$trimmed" == *'?' ]]; then
          state=waiting
          why="asked a question"
        else
          state=idle
          why="turn ended"
        fi
      fi
      ;;
    *) return 0 ;;
  esac

  prev_state="$(read_state_field "$tty_name" .state)"
  prev_since="$(read_state_field "$tty_name" .since)"
  prev_since_epoch="$(read_state_field "$tty_name" .since_epoch)"
  prev_task="$(read_state_field "$tty_name" .task)"

  # The ageing release is the one transition whose clock is neither "same state, keep it" nor "new
  # state, start now": the row must report how long the session has actually been quiet, which is the
  # moment its count was last confirmed. Same reason the monitor rebases an AskUserQuestion row onto
  # the transcript mtime instead of the state it overrode.
  if [[ -n "$quiet_since_epoch" ]]; then
    since_epoch="$quiet_since_epoch"
    since="$(iso_at "$quiet_since_epoch")"
  elif [[ "$state" == "$prev_state" && -n "$prev_since_epoch" ]]; then
    # `since` measures how long the session has been in THIS state, so it survives a repeated event
    # (a second idle_prompt Notification must not reset the clock the human is reading).
    since="$prev_since"
    since_epoch="$prev_since_epoch"
  else
    since="$(now_iso)"
    since_epoch="$(now_epoch)"
  fi

  task="$prev_task"
  if [[ -z "$task" || "$event" == "Stop" || "$event" == "UserPromptSubmit" ]]; then
    task="$(resolve_task "$transcript")"
    [[ -n "$task" ]] || task="$prev_task"
  fi

  # A non-numeric slot (a corrupted slots.json) would fail `--argjson` below, and the session would
  # then write a zero-byte state file and vanish from the monitor rather than merely misnumber.
  slot="$(resolve_slot "$tty_name")"
  case "$slot" in
    '' | *[!0-9]*) slot=0 ;;
  esac

  # Fires only on the transition into a state, never on repeats — a session sitting idle for an
  # hour must not notify once per event for that hour. The empty-prev_state test is what stops a
  # session's first event from counting as a transition: without it `"" != "idle"` holds and every
  # session notifies the instant it launches — one wholly uninformative alert per open tab.
  if [[ "${YOURPROJECT_NOTIFY:-0}" == "1" && -n "$prev_state" && "$state" != "$prev_state" ]] &&
    [[ "$state" == "waiting" || "$state" == "idle" ]]; then
    notify_cmd="${YOURPROJECT_NOTIFY_CMD:-}"
    if [[ -z "$notify_cmd" ]]; then
      osascript -e "display notification \"${task:-session} is $state\" with title \"T$(slot_label "$slot")\"" \
        >/dev/null 2>&1 || true
    else
      printf 'T%s %s %s\n' "$(slot_label "$slot")" "${task:-session}" "$state" | eval "$notify_cmd" 2>/dev/null || true
    fi
  fi

  jq -n \
    --arg tty "$tty_name" \
    --argjson slot "$slot" \
    --arg session_id "$session_id" \
    --argjson pid "${PPID:-0}" \
    --arg task "$task" \
    --arg state "$state" \
    --arg why "$why" \
    --arg since "$since" \
    --argjson since_epoch "$since_epoch" \
    --argjson updated_epoch "$(now_epoch)" \
    --arg transcript "$transcript" \
    --argjson running_agents "$running_agents" \
    '{tty:$tty, slot:$slot, session_id:$session_id, pid:$pid, task:$task, state:$state,
      why:$why, since:$since, since_epoch:$since_epoch, updated_epoch:$updated_epoch,
      transcript:$transcript, running_agents:$running_agents}' 2>/dev/null | write_state "$tty_name"
}

main
exit 0
