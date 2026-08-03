#!/usr/bin/env bash
#
# sessions-selftest.sh — prove the session-monitor state layer behaves under the transitions real
# sessions produce. Runs entirely in a temp state dir; never reads or writes real session state.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAILURES=0

YOURPROJECT_SESSIONS_DIR="$(mktemp -d)"
export YOURPROJECT_SESSIONS_DIR
YOURPROJECT_ROADMAP_DIR="$(mktemp -d)"
export YOURPROJECT_ROADMAP_DIR
# live_ttys filters by cwd against this. It must never be the real repo root: alloc_slot now probes
# liveness on every cold-path allocation, and a real claude process running this very suite (cwd
# under $ROOT) would then register as live and mask a reap bug instead of exercising it. A sentinel
# path under this suite's own temp dir can never match a real process's cwd.
YOURPROJECT_PROJECT_ROOT="$YOURPROJECT_SESSIONS_DIR/project-root-sentinel"
export YOURPROJECT_PROJECT_ROOT
# The suite-wide default: alloc_slot's cold path now forks ps/lsof, so every un-stubbed call must be
# a no-op rather than reach the real process table. The reaping section below overrides this to 0 for
# its own PATH-stubbed calls, mirroring the pattern the prune tests already use for `bash "$MON"`.
YOURPROJECT_SKIP_PS=1
export YOURPROJECT_SKIP_PS
trap 'rm -rf "$YOURPROJECT_SESSIONS_DIR" "$YOURPROJECT_ROADMAP_DIR"' EXIT

# shellcheck source=/dev/null
. "$ROOT/.claude/bin/session-common.sh"

seed_task_file() { # seed_task_file <task-id> <status> — a hermetic roadmap fixture, never the real tree
  printf -- '---\nid: %s\nstatus: %s\n---\n' "$1" "$2" >"$YOURPROJECT_ROADMAP_DIR/$1-fixture.md"
}

seed_transcript() { # seed_transcript <path> <task-id> — a clone-path reference resolve_task can find
  printf '%s\n' "{\"x\":\"cd /Users/me/proj/yourproject-fix-$2-x\"}" >"$1"
}

check() { # check <label> <expected> <actual>
  if [[ "$2" == "$3" ]]; then
    printf '  ✓ %s\n' "$1"
  else
    printf '  ✗ %s — expected %q, got %q\n' "$1" "$2" "$3" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

printf '→ slot allocation\n'
check "first tty gets slot 1" "1" "$(alloc_slot ttys001)"
check "second tty gets slot 2" "2" "$(alloc_slot ttys002)"
check "slot is sticky across calls" "1" "$(alloc_slot ttys001)"
free_slot ttys001
check "freed slot is reused" "1" "$(alloc_slot ttys003)"

printf '→ stale lock is reclaimed\n'
# A genuinely dead pid, not a guessed one: reap a real child so the pid is certain to be gone.
(:) &
DEAD_PID=$!
wait "$DEAD_PID" 2>/dev/null
printf '%s\n' "$DEAD_PID" >"$SLOTS_LOCK"
# shlock refuses to reclaim until the stale lock's ctime is at least a second old, so a test that
# steals immediately passes or fails on timing rather than on behaviour.
sleep 1.2
check "allocation proceeds past a dead holder" "3" "$(alloc_slot ttys004)"

printf '→ state file round-trip\n'
printf '{"tty":"ttys009","state":"working"}' | write_state ttys009
check "field reads back" "working" "$(read_state_field ttys009 .state)"
check "absent field is empty" "" "$(read_state_field ttys009 .nope)"

printf '→ hook transitions\n'
HOOK="$ROOT/.claude/hooks/session-state.sh"
FAKE_TTY=ttys042

emit() { # emit <json>  — runs the hook with a forced tty, as if from a real session
  printf '%s' "$1" | YOURPROJECT_FORCE_TTY="$FAKE_TTY" bash "$HOOK"
}

emit_bounded() { # emit_bounded <bound-seconds> <json> — like emit, with the ageing bound overridden
  printf '%s' "$2" | YOURPROJECT_FORCE_TTY="$FAKE_TTY" YOURPROJECT_SUBAGENT_HOLD_MAX_SECS="$1" bash "$HOOK"
}

backdate_updated() { # backdate_updated <seconds-ago> — age the stored observation without faking a clock
  local f
  f="$(state_file_for "$FAKE_TTY")"
  jq --argjson u "$(($(date +%s) - $1))" '.updated_epoch = $u' "$f" >"$f.tmp.$$" 2>/dev/null &&
    mv -f "$f.tmp.$$" "$f" 2>/dev/null
  rm -f "$f.tmp.$$" 2>/dev/null
}

backdate_since() { # backdate_since <seconds-ago> — age the stored turn-start clock the same way
  local f
  f="$(state_file_for "$FAKE_TTY")"
  jq --argjson u "$(($(date +%s) - $1))" '.since_epoch = $u' "$f" >"$f.tmp.$$" 2>/dev/null &&
    mv -f "$f.tmp.$$" "$f" 2>/dev/null
  rm -f "$f.tmp.$$" 2>/dev/null
}

emit '{"hook_event_name":"SessionStart","session_id":"s1","transcript_path":"/nonexistent","source":"startup"}'
check "SessionStart registers idle" "idle" "$(read_state_field "$FAKE_TTY" .state)"
# Not a literal 1: earlier sections of this file already consumed slots in the same state dir, so
# the assertion is that a plausible slot was assigned and then stayed put, not which integer it is.
FAKE_SLOT="$(read_state_field "$FAKE_TTY" .slot)"
case "$FAKE_SLOT" in
  '' | *[!0-9]*) printf '  ✗ SessionStart must assign a numeric slot, got %q\n' "$FAKE_SLOT" >&2
    FAILURES=$((FAILURES + 1)) ;;
  0) printf '  ✗ slot 0 means allocation failed\n' >&2; FAILURES=$((FAILURES + 1)) ;;
  *) printf '  ✓ SessionStart assigns a slot (%s)\n' "$FAKE_SLOT" ;;
esac

emit '{"hook_event_name":"UserPromptSubmit","session_id":"s1","transcript_path":"/nonexistent"}'
check "UserPromptSubmit is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "slot is stable across events" "$FAKE_SLOT" "$(read_state_field "$FAKE_TTY" .slot)"

WORKING_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
# since_epoch has 1-second resolution, so two back-to-back events land in the same second and a
# correctly-reset timestamp is numerically identical. The gap is what makes the reset observable.
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s1","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "Notification flips to waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
WAIT_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
# shellcheck disable=SC2015 # both branches are terminal prints, not a chained if/then/else.
[[ "$WAIT_SINCE" != "$WORKING_SINCE" ]] &&
  printf '  ✓ entering waiting resets since\n' ||
  { printf '  ✗ entering waiting must reset since\n' >&2; FAILURES=$((FAILURES + 1)); }

emit '{"hook_event_name":"Notification","session_id":"s1","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"still waiting"}'
check "repeat Notification does not reset since" "$WAIT_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

# Leaves slot 2 vacant, so a slot that gets re-allocated after SessionEnd lands on a lower number
# than the tab held. Without that gap a re-allocation returns the same integer and is invisible.
free_slot ttys002

emit '{"hook_event_name":"SessionEnd","session_id":"s1","transcript_path":"/nonexistent","reason":"clear"}'
check "SessionEnd removes state" "" "$(read_state_field "$FAKE_TTY" .state)"

# `/clear` is a SessionEnd immediately followed by a SessionStart on the same tty. Sticky per-tab
# numbering is the whole navigation mechanism, so it has to survive that cycle.
emit '{"hook_event_name":"SessionStart","session_id":"s1","transcript_path":"/nonexistent","source":"startup"}'
check "slot survives an end/start cycle on the same tty" "$FAKE_SLOT" "$(read_state_field "$FAKE_TTY" .slot)"

printf '→ task extraction\n'
seed_task_file TASK-8 in-dev
seed_task_file TASK-154 in-dev
FAKE_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/fake-transcript.jsonl"
printf '%s\n' \
  '{"x":"cd /Users/me/proj/yourproject-feature-TASK-8-widget"}' \
  '{"x":"cd /Users/me/proj/yourproject-fix-TASK-154-widget"}' >"$FAKE_TRANSCRIPT"
emit "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"s9\",\"transcript_path\":\"$FAKE_TRANSCRIPT\"}"
check "most recent clone reference wins" "TASK-154" "$(read_state_field "$FAKE_TTY" .task)"

printf '%s\n' '{"x":"no clone reference here at all"}' >"$FAKE_TRANSCRIPT"
emit "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"s9\",\"transcript_path\":\"$FAKE_TRANSCRIPT\"}"
check "no reference keeps the previous task" "TASK-154" "$(read_state_field "$FAKE_TTY" .task)"

emit '{"hook_event_name":"UserPromptSubmit","session_id":"s9","transcript_path":"/nonexistent"}'
check "missing transcript keeps the previous task" "TASK-154" "$(read_state_field "$FAKE_TTY" .task)"

printf '→ task resolution (resolve_task)\n'
RESOLVE_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/resolve-transcript.jsonl"

seed_task_file TASK-200 in-dev
printf '%s\n' '{"x":"cd /Users/me/proj/yourproject-fix-TASK-200-widget"}' >"$RESOLVE_TRANSCRIPT"
check "a claimed task resolves" "TASK-200" "$(resolve_task "$RESOLVE_TRANSCRIPT")"

seed_task_file TASK-201 "done"
printf '%s\n' '{"x":"cd /Users/me/proj/yourproject-feature-TASK-201-widget"}' >"$RESOLVE_TRANSCRIPT"
check "a done task resolves to nothing" "" "$(resolve_task "$RESOLVE_TRANSCRIPT")"

seed_task_file TASK-202 in-dev
printf '%s\n' \
  '{"x":"cd /Users/me/proj/yourproject-fix-TASK-202-widget"}' \
  '{"x":"cd /Users/me/proj/yourproject-feature-TASK-201-widget"}' >"$RESOLVE_TRANSCRIPT"
check "the most recent claimed reference wins over a more recent unclaimed one" \
  "TASK-202" "$(resolve_task "$RESOLVE_TRANSCRIPT")"

seed_task_file TASK-203 in-dev
printf '%s\n' '{"x":"discussed TASK-203 in passing, no clone path"}' >"$RESOLVE_TRANSCRIPT"
check "a bare mention with no clone path resolves to nothing" "" "$(resolve_task "$RESOLVE_TRANSCRIPT")"

# A session's own clone path recurs on nearly every line — pin the dedupe so a future edit cannot
# silently reintroduce an O(candidates) walk (a real transcript can carry thousands of repeats).
DEDUPE_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/dedupe-transcript.jsonl"
for _ in $(seq 1 500); do
  printf '{"x":"cd /Users/me/proj/yourproject-fix-TASK-204-widget"}\n'
done >"$DEDUPE_TRANSCRIPT"
check "repeated references to one clone path collapse to a single candidate" \
  "TASK-204" "$(candidate_tasks "$DEDUPE_TRANSCRIPT")"

printf '→ hook never breaks the session\n'
printf 'not json at all' | YOURPROJECT_FORCE_TTY="$FAKE_TTY" bash "$HOOK"
check "garbage input still exits 0" "0" "$?"
printf '{"hook_event_name":"Stop"}' | YOURPROJECT_FORCE_TTY="" bash "$HOOK"
check "unresolvable tty still exits 0" "0" "$?"

# A corrupted slots.json entry must not reach `jq -n --argjson slot`: that call fails on a
# non-numeric value and the session then writes a zero-byte state file, going silently invisible.
CORRUPT_TTY=ttys050
jq --arg t "$CORRUPT_TTY" '.[$t] = "not-a-number"' "$SLOTS_FILE" >"$SLOTS_FILE.probe" &&
  mv -f "$SLOTS_FILE.probe" "$SLOTS_FILE"
printf '%s' '{"hook_event_name":"SessionStart","session_id":"s5","transcript_path":"/nonexistent","source":"startup"}' |
  YOURPROJECT_FORCE_TTY="$CORRUPT_TTY" bash "$HOOK"
check "a non-numeric slot still yields a readable state file" "idle" "$(read_state_field "$CORRUPT_TTY" .state)"

printf '→ Stop classification\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done — the gate is green and the PR is merged."}'
check "completion is idle" "idle" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Which approach do you want me to take?"}'
check "trailing question is waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Shall I proceed?   \n"}'
check "trailing whitespace still detected" "waiting" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":""}'
check "empty message is idle" "idle" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ Stop with background subagents\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[{"id":"a1","type":"subagent","status":"running","description":"x","agent_type":"implementer"}]}'
check "one running subagent means working, not idle" "working" "$(read_state_field "$FAKE_TTY" .state)"
# The exact string, not a substring: "1 subagents running" would pass a loose `*subagents running*`
# match, so singular/plural must be pinned precisely.
check "why is grammatical for one subagent" "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "why is plural for two subagents" "2 subagents running" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[]}'
check "an empty background_tasks array falls through to idle" "idle" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Which one?"}'
check "a missing background_tasks field falls through to waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[{"id":"a1","status":"completed"}]}'
check "a non-running entry counts as none in flight" "idle" "$(read_state_field "$FAKE_TTY" .state)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[{"id":"a1","status":"running"}]}'
check "working again once a subagent is back in flight" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[]}'
check "the next empty-array Stop self-corrects out of working" "idle" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ Notification typing\n'
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"auth_success","message":"logged in"}'
check "auth_success does not mean waiting" "idle" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ idle_prompt does not clobber a working-with-subagents state\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "idle_prompt with no background_tasks falls back to the stored working state" \
  "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why still names the one subagent" "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "Stop with two running subagents is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "idle_prompt falls back and keeps the plural why" \
  "2 subagents running" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[]}'
check "Stop with an empty background_tasks array is idle" "idle" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "idle_prompt after no subagents still flips to waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is needs input, unchanged behavior" "needs input" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with a running subagent is working again" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"permission_prompt","message":"waiting"}'
check "permission_prompt still wins over a running subagent" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "permission_prompt why is needs input" "needs input" "$(read_state_field "$FAKE_TTY" .why)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[]}'
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","background_tasks":[{"id":"a1","status":"running"}]}'
check "idle_prompt carrying its own running background_tasks stays working" \
  "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why reflects the idle_prompt payload's own subagent count" \
  "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ idle_prompt held state preserves since_epoch\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
HELD_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
# 1-second resolution again: an early `return 0` that leaves the state file untouched must produce
# a byte-identical since_epoch, not merely one that happens to round to the same value.
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "since_epoch survives a held idle_prompt unchanged" "$HELD_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"
check "state is still working after the held idle_prompt" "working" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ idle_prompt with its own empty background_tasks overrides stored working state\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","background_tasks":[]}'
check "idle_prompt's own empty background_tasks overrides the stored working state" \
  "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is needs input when the payload's own snapshot is empty" \
  "needs input" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ SubagentStop refreshes the count without resetting since_epoch\n'
# Establishes a `working` starting state explicitly, rather than relying on whatever the previous
# section left behind: SubagentStop leaves a `waiting` row alone, so this section's own
# precondition must not be `waiting`.
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "SubagentStop with two running is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why is plural for two subagents" "2 subagents running" "$(read_state_field "$FAKE_TTY" .why)"
check "running_agents is 2" "2" "$(read_state_field "$FAKE_TTY" .running_agents)"

SUBAGENT_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
# 1-second resolution again: the invariant under test is that a why-only change within the same
# `working` state must not reset the clock.
sleep 1.1
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[{"id":"a1","status":"running"}]}'
check "SubagentStop count refresh drops to one running" "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"
check "since_epoch unchanged across a count refresh within working" \
  "$SUBAGENT_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

printf '→ SubagentStop with none left releases the hold without the Stop heuristic\n'
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[]}'
check "SubagentStop with zero remaining stays working" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why is empty, not turn ended or a question guess" "" "$(read_state_field "$FAKE_TTY" .why)"
check "running_agents is 0 on zero-subagent SubagentStop" "0" "$(read_state_field "$FAKE_TTY" .running_agents)"

printf '→ SubagentStop must not demote a waiting session\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"permission_prompt","message":"waiting"}'
check "permission_prompt is waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
WAITING_BLOCK_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
sleep 1.1
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[]}'
check "SubagentStop with none left does not demote a waiting session" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is still needs input" "needs input" "$(read_state_field "$FAKE_TTY" .why)"
check "since_epoch is unchanged across a releasing SubagentStop" \
  "$WAITING_BLOCK_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"permission_prompt","message":"waiting"}'
WAITING_BLOCK_SINCE2="$(read_state_field "$FAKE_TTY" .since_epoch)"
sleep 1.1
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[{"id":"a1","status":"running"}]}'
check "SubagentStop with one still running also does not demote a waiting session" \
  "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is still needs input" "needs input" "$(read_state_field "$FAKE_TTY" .why)"
check "since_epoch is unchanged" "$WAITING_BLOCK_SINCE2" "$(read_state_field "$FAKE_TTY" .since_epoch)"

emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "regression: Stop with two running subagents is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[{"id":"a1","status":"running"}]}'
check "regression: the normal path still refreshes to working" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "regression: why reflects the refreshed count" "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ SubagentStop with an absent background_tasks field leaves a held state alone\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "Stop with two running subagents is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent"}'
check "SubagentStop with no background_tasks field at all leaves the held state alone" \
  "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why still names both subagents" "2 subagents running" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ a cleanly-completing subagent releases the hold\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[]}'
check "SubagentStop with none left releases to working with empty why" \
  "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "idle_prompt after the release finally reaches waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is needs input — this was the wedge before the release path existed" \
  "needs input" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ the idle_prompt hold is not regressed by running_agents\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "Stop with two running subagents is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "idle_prompt still held working with two subagents" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why still names both subagents" "2 subagents running" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ running_agents is written by every state-writing path\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Done.","background_tasks":[]}'
check "running_agents is 0 on a plain Stop" "0" "$(read_state_field "$FAKE_TTY" .running_agents)"
emit '{"hook_event_name":"UserPromptSubmit","session_id":"s2","transcript_path":"/nonexistent"}'
check "running_agents is 0 on UserPromptSubmit" "0" "$(read_state_field "$FAKE_TTY" .running_agents)"
emit '{"hook_event_name":"SessionStart","session_id":"s2","transcript_path":"/nonexistent","source":"startup"}'
check "running_agents is 0 on SessionStart" "0" "$(read_state_field "$FAKE_TTY" .running_agents)"

printf '→ a held state inside the bound stays held\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
INSIDE_BOUND_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
backdate_updated 1700
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "a hold inside the bound stays working" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why is unchanged inside the bound" "1 subagent running" "$(read_state_field "$FAKE_TTY" .why)"
check "since_epoch is unchanged inside the bound" "$INSIDE_BOUND_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

printf '→ a held state past the bound releases\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 1801
# Not the pre-release working row's since_epoch: the release rebases since_epoch onto the
# confirmed-at epoch, so this case pins that outcome — capture the value backdate_updated just
# wrote and assert the release adopts exactly it. The next case pins the same rebasing more
# strictly, with since_epoch and updated_epoch deliberately
# different so the two cannot be confused for the pre-fix "preserved unchanged" behaviour.
PAST_BOUND_UPDATED="$(read_state_field "$FAKE_TTY" .updated_epoch)"
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "past the bound the row releases to waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why names the single subagent going quiet" "1 subagent went quiet" "$(read_state_field "$FAKE_TTY" .why)"
check "running_agents keeps the last known count" "1" "$(read_state_field "$FAKE_TTY" .running_agents)"
check "since_epoch is rebased onto the confirmed-at epoch" \
  "$PAST_BOUND_UPDATED" "$(read_state_field "$FAKE_TTY" .since_epoch)"

printf '→ the released row reports the quiet moment, not the turn start\n'
# The bug this catches: `since_epoch` self-preserved from the `working` row, which dates from the
# turn's UserPromptSubmit — not from when the session actually went quiet. Since and updated must
# differ for this to be observable, so the turn is backdated much further back than the count was
# last confirmed.
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
STALE_ISO="$(read_state_field "$FAKE_TTY" .since)"
backdate_since 5400 # the turn began 90 minutes ago
backdate_updated 1801 # the count was last confirmed just over 30 minutes ago
QUIET_MOMENT="$(read_state_field "$FAKE_TTY" .updated_epoch)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "a stale 90-minute-old turn start still releases past the bound" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "since_epoch is the confirmed-at moment, not the 90-minute-old turn start" \
  "$QUIET_MOMENT" "$(read_state_field "$FAKE_TTY" .since_epoch)"
# shellcheck disable=SC2015 # both branches are terminal prints, not a chained if/then/else.
[[ "$(read_state_field "$FAKE_TTY" .since)" != "$STALE_ISO" ]] &&
  printf '  ✓ since (ISO) is rewritten, not left as the stale pre-release string\n' ||
  { printf '  ✗ since (ISO) must be rewritten on release, not left stale\n' >&2; FAILURES=$((FAILURES + 1)); }

printf '→ ageing release is grammatical for two subagents\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"},{"id":"a2","status":"running"}]}'
check "Stop with two running subagents is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 1801
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "past the bound with two subagents still releases" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is plural for two subagents going quiet" "2 subagents went quiet" "$(read_state_field "$FAKE_TTY" .why)"
check "running_agents keeps the last known count of two" "2" "$(read_state_field "$FAKE_TTY" .running_agents)"

printf '→ a clean SubagentStop release wins before ageing applies\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 5000
emit '{"hook_event_name":"SubagentStop","session_id":"s2","transcript_path":"/nonexistent","background_tasks":[]}'
check "a clean SubagentStop release still wins over a stale hold" "working" "$(read_state_field "$FAKE_TTY" .state)"
check "why is empty on the clean release" "" "$(read_state_field "$FAKE_TTY" .why)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "the next idle_prompt reaches ordinary waiting, not an aged-out one" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is needs input, not went quiet" "needs input" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ a repeat idle_prompt after an age release keeps the signal\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 1801
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "the first idle_prompt past the bound releases to waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
REPEAT_QUIET_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"still waiting"}'
check "a repeat idle_prompt keeps the went-quiet why, not the generic needs input" \
  "1 subagent went quiet" "$(read_state_field "$FAKE_TTY" .why)"
check "state stays waiting on the repeat" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "since_epoch is unchanged on the repeat" "$REPEAT_QUIET_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

printf '→ ageing never demotes a waiting row\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"permission_prompt","message":"waiting"}'
check "permission_prompt is waiting" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
DEMOTE_GUARD_SINCE="$(read_state_field "$FAKE_TTY" .since_epoch)"
backdate_updated 5000
sleep 1.1
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "ageing does not touch an already-waiting row" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why is still needs input, not went quiet" "needs input" "$(read_state_field "$FAKE_TTY" .why)"
check "since_epoch is unchanged" "$DEMOTE_GUARD_SINCE" "$(read_state_field "$FAKE_TTY" .since_epoch)"

printf '→ YOURPROJECT_SUBAGENT_HOLD_MAX_SECS overrides the default bound\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 10
emit_bounded 5 '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "a shorter override releases sooner than the default" "waiting" "$(read_state_field "$FAKE_TTY" .state)"
check "why names the single subagent going quiet under the override" \
  "1 subagent went quiet" "$(read_state_field "$FAKE_TTY" .why)"

printf '→ a non-numeric override falls back to the default bound\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 10
emit_bounded notanumber '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "a junk override falls back to the 1800s default, well past 10s" "working" "$(read_state_field "$FAKE_TTY" .state)"
# Paired with the case above: on its own, "holds at 10s" passes just as well if the fallback
# actually worked (1800s) or if held_beyond_bound merely crashed and always returns 1. Backdating
# past 1800s and requiring a release pins the fallback at exactly 1800, not just "did not release".
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 1801
emit_bounded notanumber '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "the same junk override releases once past the 1800s default" "waiting" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ a zero-padded override is rejected, not read as octal\n'
# `0600` looks like "600 seconds" but bash arithmetic reads a leading-zero integer as octal, so an
# unguarded bound would silently become 384 (0600 in octal) — 08/09 go further and make bash's
# arithmetic itself error. Both must fall back to the 1800s default, the safe direction (it can
# only lengthen the bound, never shorten it).
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 500
emit_bounded 0600 '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "0600 falls back to 1800s rather than octal 384, so 500s stays held" \
  "working" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ no evidence, no release\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
NO_EVIDENCE_STATE_FILE="$(state_file_for "$FAKE_TTY")"
jq 'del(.updated_epoch)' "$NO_EVIDENCE_STATE_FILE" >"$NO_EVIDENCE_STATE_FILE.probe" &&
  mv -f "$NO_EVIDENCE_STATE_FILE.probe" "$NO_EVIDENCE_STATE_FILE"
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}'
check "a missing updated_epoch holds rather than releases" "working" "$(read_state_field "$FAKE_TTY" .state)"

printf '→ the hook still exits 0 on the ageing release path\n'
emit '{"hook_event_name":"Stop","session_id":"s2","transcript_path":"/nonexistent","last_assistant_message":"Working.","background_tasks":[{"id":"a1","status":"running"}]}'
check "Stop with one running subagent is working" "working" "$(read_state_field "$FAKE_TTY" .state)"
backdate_updated 1801
emit '{"hook_event_name":"Notification","session_id":"s2","transcript_path":"/nonexistent","notification_type":"idle_prompt","message":"waiting"}' >/dev/null
check "the releasing idle_prompt still exits 0" "0" "$?"

printf '→ monitor rendering\n'
MON="$ROOT/.claude/bin/sessions.sh"
rm -f "$YOURPROJECT_SESSIONS_DIR"/*.json 2>/dev/null

seed_state() { # seed_state <tty> <slot> <task> <state> <age_seconds>
  # The monitor now resolves TASK from the transcript on every render rather than trusting the
  # stored field, so a row that must display a task needs a transcript claiming it, not just the
  # field itself.
  local transcript=""
  if [[ -n "$3" ]]; then
    seed_task_file "$3" in-dev
    transcript="$YOURPROJECT_SESSIONS_DIR/.seed-transcript-$1.jsonl"
    seed_transcript "$transcript" "$3"
  fi
  jq -n --arg tty "$1" --argjson slot "$2" --arg task "$3" --arg state "$4" \
    --argjson since_epoch "$(($(date +%s) - $5))" --arg transcript "$transcript" \
    '{tty:$tty, slot:$slot, session_id:"x", pid:1, task:$task, state:$state, why:"seeded",
      since:"2026-07-31T00:00:00Z", since_epoch:$since_epoch, updated_epoch:$since_epoch,
      transcript:$transcript}' | write_state "$1"
}

seed_state ttys100 7 TASK-39 idle 843
seed_state ttys101 1 TASK-10 working 121
seed_state ttys102 3 TASK-116 waiting 252

# Pattern checks go through this rather than `grep -q ... && printf ... || { ... }`: in that form a
# failure of the middle command also runs the failure branch, so a check can report failure for a
# reason unrelated to what it tests.
check_match() { # check_match <label> <haystack> <extended-regex>
  if printf '%s' "$2" | grep -qE "$3"; then
    printf '  ✓ %s\n' "$1"
  else
    printf '  ✗ %s — no match for %q in:\n%s\n' "$1" "$3" "$2" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

OUT="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check "rows sort by slot" "1 3 7" "$(printf '%s' "$OUT" | awk 'NR>1 {printf "%s ", $2}' | sed 's/ $//')"
check_match "task id rendered" "$OUT" 'TASK-116'
check_match "843s renders as 14m03s" "$OUT" '14m0[0-9]s'

# The empty-while-working case: UserPromptSubmit fires before the session has `cd`'d into its
# clone, so the hook stores task:"" — the table must still resolve it from the transcript.
seed_task_file TASK-210 in-dev
EMPTY_TASK_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/empty-task-transcript.jsonl"
seed_transcript "$EMPTY_TASK_TRANSCRIPT" TASK-210
jq -n --arg t ttys111 --arg tr "$EMPTY_TASK_TRANSCRIPT" --argjson se "$(date +%s)" \
  '{tty:$t, slot:16, session_id:"x", pid:1, task:"", state:"working", why:"seeded",
    since:"2026-07-31T00:00:00Z", since_epoch:$se, updated_epoch:$se, transcript:$tr}' |
  write_state ttys111
OUT_EMPTY_TASK="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check_match "an empty stored task still renders from the transcript" "$OUT_EMPTY_TASK" 'TASK-210 +working'

# The stale-when-idle case at the table level, not just the resolver level: a session whose
# transcript names only a finished task must render `?` rather than keep advertising that task.
seed_task_file TASK-211 "done"
DONE_TASK_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/done-task-transcript.jsonl"
seed_transcript "$DONE_TASK_TRANSCRIPT" TASK-211
jq -n --arg t ttys112 --arg tr "$DONE_TASK_TRANSCRIPT" --argjson se "$(date +%s)" \
  '{tty:$t, slot:17, session_id:"x", pid:1, task:"TASK-211", state:"working", why:"seeded",
    since:"2026-07-31T00:00:00Z", since_epoch:$se, updated_epoch:$se, transcript:$tr}' |
  write_state ttys112
OUT_DONE_TASK="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check "a transcript naming only a done task renders ? in the table" \
  "?" "$(printf '%s\n' "$OUT_DONE_TASK" | awk '$3 == "ttys112" { print $4 }')"

printf '→ transcript overrides a stale working state\n'
seed_task_file TASK-77 in-dev
BLOCKED_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/blocked.jsonl"
printf '%s\n' \
  '{"x":"cd /Users/me/proj/yourproject-fix-TASK-77-x"}' \
  '{"type":"user","message":{"content":[{"type":"text","text":"go"}]}}' \
  '{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"tool_use","name":"Bash"}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion"}]}}' \
  >"$BLOCKED_TRANSCRIPT"
jq -n --arg t ttys104 --arg tr "$BLOCKED_TRANSCRIPT" --argjson se "$(date +%s)" \
  '{tty:$t, slot:2, session_id:"x", pid:1, task:"TASK-77", state:"working", why:"seeded",
    since:"2026-07-31T00:00:00Z", since_epoch:$se, updated_epoch:$se, transcript:$tr}' |
  write_state ttys104
OUT_BLOCKED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check_match "AskUserQuestion detected as waiting despite hook saying working" "$OUT_BLOCKED" 'TASK-77 +waiting'

# The sidechain entry above is a subagent turn. Subagent turns share the transcript, so a scan that
# forgets to filter them reads a subagent's last message instead of the session's.
printf '%s\n' \
  '{"x":"cd /Users/me/proj/yourproject-fix-TASK-77-x"}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion"}]}}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"answered"}]}}' \
  >"$BLOCKED_TRANSCRIPT"
OUT_ANSWERED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check_match "answered question reverts to the hook state" "$OUT_ANSWERED" 'TASK-77 +working'

printf '→ pruning\n'
seed_state ttys103 9 TASK-8 working 10
YOURPROJECT_SKIP_PS=1 bash "$MON" --once >/dev/null
check "state file survives when ps is skipped" "working" "$(read_state_field ttys103 .state)"

printf '→ prune safety\n'
presence() { # presence <path> — "present"/"absent", as a value a check can compare
  if [[ -e "$1" ]]; then printf 'present\n'; else printf 'absent\n'; fi
}

# Liveness comes from `ps` + `lsof`; stubbing them is the only way to exercise the prune branch
# without depending on which real sessions happen to be running while the self-test runs.
STUB_NONE="$YOURPROJECT_SESSIONS_DIR/stub-none"
STUB_LIVE="$YOURPROJECT_SESSIONS_DIR/stub-live"
mkdir -p "$STUB_NONE" "$STUB_LIVE"
printf '#!/bin/sh\nexit 0\n' >"$STUB_NONE/ps"
cat >"$STUB_LIVE/ps" <<EOF
#!/bin/sh
echo "4242 ttys777 /usr/local/bin/claude"
EOF
cat >"$STUB_LIVE/lsof" <<EOF
#!/bin/sh
printf 'p4242\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF
chmod +x "$STUB_NONE/ps" "$STUB_LIVE/ps" "$STUB_LIVE/lsof"

seed_state ttys105 11 TASK-9 working 5
OUT_NOLIVE="$(PATH="$STUB_NONE:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once)"
check "an empty liveness list does not prune" "working" "$(read_state_field ttys105 .state)"
check_match "state is still rendered when liveness is unknown" "$OUT_NOLIVE" 'TASK-9 +working'

GHOST_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/ghost.jsonl"
: >"$GHOST_TRANSCRIPT"
jq -n --arg t ttys106 --arg tr "$GHOST_TRANSCRIPT" --argjson se "$(date +%s)" \
  '{tty:$t, slot:12, session_id:"x", pid:1, task:"TASK-12", state:"working", why:"seeded",
    since:"2026-07-31T00:00:00Z", since_epoch:$se, updated_epoch:$se, transcript:$tr}' |
  write_state ttys106
printf '0 0\n' >"$YOURPROJECT_SESSIONS_DIR/.scan-ghost.jsonl"
printf 'not json at all' | write_state ttys107

miss_passes() { # miss_passes <count> — run the monitor <count> times against the live stub
  local i
  for ((i = 0; i < $1; i++)); do
    PATH="$STUB_LIVE:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once >/dev/null
  done
}

miss_passes 3
check "a tty with no live process is pruned" "" "$(read_state_field ttys106 .state)"
check "pruning removes the transcript scan cache" "absent" "$(presence "$YOURPROJECT_SESSIONS_DIR/.scan-ghost.jsonl")"
check "an unparseable state file is removed" "absent" "$(presence "$(state_file_for ttys107)")"

printf '→ prune needs consecutive misses\n'
# A non-empty live list can still be incomplete — a launcher the ps matcher misses, or an lsof that
# fails for one pid while succeeding for others. A session blocked on AskUserQuestion fires no
# hooks, so a state file pruned on a single bad pass is never recreated and its row is gone for good.
seed_state ttys108 13 TASK-13 working 5
miss_passes 1
check "one miss does not prune" "working" "$(read_state_field ttys108 .state)"
miss_passes 1
check "two misses do not prune" "working" "$(read_state_field ttys108 .state)"
miss_passes 1
check "the third consecutive miss prunes" "" "$(read_state_field ttys108 .state)"
check "pruning removes the miss counter" "absent" "$(presence "$YOURPROJECT_SESSIONS_DIR/.miss-ttys108")"

# ttys109 is live in this stub, so a pass through it is a presence that must clear the counter.
STUB_FLAP="$YOURPROJECT_SESSIONS_DIR/stub-flap"
mkdir -p "$STUB_FLAP"
cat >"$STUB_FLAP/ps" <<EOF
#!/bin/sh
echo "4242 ttys777 /usr/local/bin/claude"
echo "4343 ttys109 /usr/local/bin/claude"
EOF
cat >"$STUB_FLAP/lsof" <<EOF
#!/bin/sh
printf 'p4242\nn$YOURPROJECT_PROJECT_ROOT\np4343\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF
chmod +x "$STUB_FLAP/ps" "$STUB_FLAP/lsof"

seed_state ttys109 14 TASK-14 working 5
miss_passes 2
PATH="$STUB_FLAP:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once >/dev/null
check "reappearing clears the miss counter" "absent" "$(presence "$YOURPROJECT_SESSIONS_DIR/.miss-ttys109")"
miss_passes 2
check "non-consecutive misses never accumulate to a prune" "working" "$(read_state_field ttys109 .state)"

# The empty-list gate has to short-circuit before the counter is touched. If an empty list counted
# as a miss, three consecutive unknown-liveness passes would walk every session to the threshold and
# delete them all — the exact failure the gate exists to prevent, just three passes later.
seed_state ttys110 15 TASK-15 working 5
for _ in 1 2 3 4; do
  PATH="$STUB_NONE:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once >/dev/null
done
check "empty lists never prune" "working" "$(read_state_field ttys110 .state)"
check "empty lists never count as a miss" "absent" "$(presence "$YOURPROJECT_SESSIONS_DIR/.miss-ttys110")"
miss_passes 2
check "a genuine miss run still survives two passes" "working" "$(read_state_field ttys110 .state)"
miss_passes 1
check "and prunes on the third" "" "$(read_state_field ttys110 .state)"

printf '→ argument validation\n'
bash "$MON" --interval foo --once >/dev/null 2>&1
check "a non-numeric interval is rejected" "1" "$?"

printf '→ state dir resolution\n'
# The monitor is run by a human from an arbitrary cwd with CLAUDE_PROJECT_DIR unset, so it must
# anchor its state dir to the repo it lives in rather than to `.`.
REPO_SESSIONS="$ROOT/.claude/local/sessions"
mkdir -p "$REPO_SESSIONS"
seed_task_file TASK-900 in-dev
PROBE_TRANSCRIPT="$YOURPROJECT_SESSIONS_DIR/probe-transcript.jsonl"
seed_transcript "$PROBE_TRANSCRIPT" TASK-900
printf '%s' "{\"tty\":\"ttys900\",\"slot\":42,\"task\":\"TASK-900\",\"state\":\"idle\",\"why\":\"probe\",\"since_epoch\":0,\"transcript\":\"$PROBE_TRANSCRIPT\"}" \
  >"$REPO_SESSIONS/ttys900.json"
OUT_SUBDIR="$(cd "$ROOT/apps" &&
  env -u YOURPROJECT_SESSIONS_DIR -u CLAUDE_PROJECT_DIR PATH="$STUB_NONE:$PATH" bash "$MON" --once)"
# This run resolves YOURPROJECT_SESSIONS_DIR to the real repo state dir on purpose (that's what it is
# proving); resolve_task's scan cache lands there too and must not survive the suite.
rm -f "$REPO_SESSIONS/ttys900.json" "$REPO_SESSIONS/.taskscan-${PROBE_TRANSCRIPT##*/}"
check_match "monitor reads the repo state dir from any cwd" "$OUT_SUBDIR" 'TASK-900'

printf '→ excluding a terminal\n'
EXCLUDE_TTY=ttys300
EXCLUDE_SLOT="$(alloc_slot "$EXCLUDE_TTY")"
seed_state "$EXCLUDE_TTY" "$EXCLUDE_SLOT" TASK-20 working 5
OUT_BEFORE="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check_match "the terminal renders before exclusion" "$OUT_BEFORE" "$EXCLUDE_TTY"

EXCL_OUT="$(YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$MON" --exclude)"
check "--exclude reports the tty it marked" "0" "$?"
check_match "--exclude names the tty" "$EXCL_OUT" "$EXCLUDE_TTY"
check "excluding frees the slot" "" "$(jq -r --arg t "$EXCLUDE_TTY" '.[$t] // empty' "$SLOTS_FILE")"

OUT_EXCLUDED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
if printf '%s' "$OUT_EXCLUDED" | grep -qF "$EXCLUDE_TTY"; then
  printf '  ✗ excluded terminal still rendered a row\n' >&2
  FAILURES=$((FAILURES + 1))
else
  printf '  ✓ excluded terminal renders no row\n'
fi
check_match "footer reports the excluded count" "$OUT_EXCLUDED" '1 session excluded \(picker\)'
check "exclusion does not delete the state file" "working" "$(read_state_field "$EXCLUDE_TTY" .state)"

# /clear and a `claude` restart are a SessionEnd immediately followed by a SessionStart on the
# same tty — the mark must not live in the state file that cycle replaces.
YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"SessionEnd","session_id":"s7","transcript_path":"/nonexistent","reason":"clear"}' \
  >/dev/null
YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"SessionStart","session_id":"s7","transcript_path":"/nonexistent","source":"startup"}' \
  >/dev/null
OUT_AFTER_RESTART="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
if printf '%s' "$OUT_AFTER_RESTART" | grep -qF "$EXCLUDE_TTY"; then
  printf '  ✗ exclusion did not survive a SessionEnd/SessionStart cycle\n' >&2
  FAILURES=$((FAILURES + 1))
else
  printf '  ✓ exclusion survives a SessionEnd/SessionStart cycle on the same tty\n'
fi

INCL_OUT="$(YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$MON" --include)"
check "--include reports the tty it restored" "0" "$?"
check_match "--include names the tty" "$INCL_OUT" "$EXCLUDE_TTY"

OUT_INCLUDED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
check_match "included terminal renders a row again" "$OUT_INCLUDED" "$EXCLUDE_TTY"
if printf '%s' "$OUT_INCLUDED" | grep -q 'excluded'; then
  printf '  ✗ footer printed with nothing excluded\n' >&2
  FAILURES=$((FAILURES + 1))
else
  printf '  ✓ no footer when nothing is excluded\n'
fi

printf '→ an excluded tty does not reacquire its slot from its own hook event\n'
HOOK_EXCL_TTY=ttys360
HOOK_EXCL_SLOT="$(alloc_slot "$HOOK_EXCL_TTY")"
seed_state "$HOOK_EXCL_TTY" "$HOOK_EXCL_SLOT" TASK-24 working 5
YOURPROJECT_FORCE_TTY="$HOOK_EXCL_TTY" bash "$MON" --exclude >/dev/null

YOURPROJECT_FORCE_TTY="$HOOK_EXCL_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"UserPromptSubmit","session_id":"h1","transcript_path":"/nonexistent"}' \
  >/dev/null
check "the hook still exits 0 for an excluded tty" "0" "$?"
check "UserPromptSubmit does not reacquire the freed slot" "" \
  "$(jq -r --arg t "$HOOK_EXCL_TTY" '.[$t] // empty' "$SLOTS_FILE")"

YOURPROJECT_FORCE_TTY="$HOOK_EXCL_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"Stop","session_id":"h1","transcript_path":"/nonexistent"}' \
  >/dev/null
check "Stop does not reacquire it either" "" \
  "$(jq -r --arg t "$HOOK_EXCL_TTY" '.[$t] // empty' "$SLOTS_FILE")"
check "the state file the hook wrote records slot 0" "0" "$(read_state_field "$HOOK_EXCL_TTY" .slot)"

OUT_HOOK_EXCLUDED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
if printf '%s' "$OUT_HOOK_EXCLUDED" | grep -qF "$HOOK_EXCL_TTY"; then
  printf '  ✗ excluded terminal rendered a row after further hook events\n' >&2
  FAILURES=$((FAILURES + 1))
else
  printf '  ✓ excluded terminal still renders no row after further hook events\n'
fi
check_match "still counted in the excluded footer" "$OUT_HOOK_EXCLUDED" '1 session excluded \(picker\)'

# Self-healing: an --exclude whose free_slot lost the lock leaves a stale entry behind — the next
# hook event, not another --exclude, is what has to clear it.
jq --arg t "$HOOK_EXCL_TTY" --argjson s "$HOOK_EXCL_SLOT" '.[$t] = $s' "$SLOTS_FILE" \
  >"$SLOTS_FILE.tmp.$$" && mv -f "$SLOTS_FILE.tmp.$$" "$SLOTS_FILE"
rm -f "$SLOTS_FILE.tmp.$$"
YOURPROJECT_FORCE_TTY="$HOOK_EXCL_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"UserPromptSubmit","session_id":"h1","transcript_path":"/nonexistent"}' \
  >/dev/null
check "a stale entry left by a lost lock is cleared by the next hook event" "" \
  "$(jq -r --arg t "$HOOK_EXCL_TTY" '.[$t] // empty' "$SLOTS_FILE")"

clear_excluded "$HOOK_EXCL_TTY"
rm -f "$(state_file_for "$HOOK_EXCL_TTY")"

printf '→ --include re-allocates a slot taken while excluded\n'
YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$MON" --exclude >/dev/null
# The freed slot lands on a new tab, so ttys300's stale .slot field would otherwise collide with it.
STOLEN_SLOT="$(alloc_slot ttys302)"
seed_state ttys302 "$STOLEN_SLOT" TASK-23 working 5
YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$MON" --include >/dev/null
# The collision fix has to survive resolve_slot too: a hook event firing right after --include
# must not hand the now-live EXCLUDE_TTY back the number ttys302 took while it was excluded.
YOURPROJECT_FORCE_TTY="$EXCLUDE_TTY" bash "$HOOK" \
  <<<'{"hook_event_name":"UserPromptSubmit","session_id":"s300","transcript_path":"/nonexistent"}' \
  >/dev/null
OUT_REINCLUDED="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
REINCLUDED_SLOT="$(printf '%s\n' "$OUT_REINCLUDED" | awk -v t="$EXCLUDE_TTY" '$3 == t { print $2 }')"
STOLEN_ROW_SLOT="$(printf '%s\n' "$OUT_REINCLUDED" | awk -v t="ttys302" '$3 == t { print $2 }')"
if [[ -n "$REINCLUDED_SLOT" && "$REINCLUDED_SLOT" != "$STOLEN_ROW_SLOT" ]]; then
  printf '  ✓ re-included tty gets a slot distinct from the one taken while it was excluded\n'
else
  printf '  ✗ re-included tty (%q) and the tty that took its old slot (%q) render the same slot\n' \
    "$REINCLUDED_SLOT" "$STOLEN_ROW_SLOT" >&2
  FAILURES=$((FAILURES + 1))
fi

printf '→ excluding a tty with no state file yet\n'
# The primary use case: a picker terminal runs --exclude before its first hook has fired, so it has
# no state file — only live_ttys (via the "no hooks yet" branch) can see it at all.
NOHOOK_TTY=ttys777
rm -f "$(state_file_for "$NOHOOK_TTY")" 2>/dev/null
YOURPROJECT_FORCE_TTY="$NOHOOK_TTY" bash "$MON" --exclude >/dev/null
OUT_NOHOOK="$(PATH="$STUB_LIVE:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once)"
if printf '%s' "$OUT_NOHOOK" | grep -qF "$NOHOOK_TTY"; then
  printf '  ✗ a hookless excluded terminal still rendered a row\n' >&2
  FAILURES=$((FAILURES + 1))
else
  printf '  ✓ a hookless excluded terminal renders no row\n'
fi
check_match "the footer counts a hookless excluded terminal" "$OUT_NOHOOK" '1 session excluded \(picker\)'
YOURPROJECT_FORCE_TTY="$NOHOOK_TTY" bash "$MON" --include >/dev/null

printf '→ a leaked marker for a tty that never got a state file is reaped\n'
LEAK_TTY=ttys778
rm -f "$(state_file_for "$LEAK_TTY")" 2>/dev/null
YOURPROJECT_FORCE_TTY="$LEAK_TTY" bash "$MON" --exclude >/dev/null
check "the marker exists right after --exclude" "present" "$(presence "$(exclude_marker_for "$LEAK_TTY")")"
# STUB_NONE reports nothing live, which never prunes (evidence rule); the marker must outlast that.
for _ in 1 2 3; do
  PATH="$STUB_NONE:$PATH" YOURPROJECT_SKIP_PS=0 bash "$MON" --once >/dev/null
done
check "a leaked marker survives while liveness is unknown" "present" "$(presence "$(exclude_marker_for "$LEAK_TTY")")"
# STUB_LIVE reports ttys777 alive and nothing else — ttys778 is genuinely, consecutively absent.
miss_passes 3
check "the marker is reaped once the tty is confirmed gone" "absent" "$(presence "$(exclude_marker_for "$LEAK_TTY")")"

printf '→ status line\n'
SL="$ROOT/.claude/bin/session-statusline.sh"
seed_state ttys200 4 TASK-11 waiting 90

SL_OUT="$(printf '{"session_id":"x","cwd":"/tmp"}' | YOURPROJECT_FORCE_TTY=ttys200 bash "$SL")"
check "status line names its slot" "T4" "$(printf '%s' "$SL_OUT" | awk '{print $1}')"
check_match "status line shows the task" "$SL_OUT" 'TASK-11'
check_match "status line shows the state" "$SL_OUT" 'waiting'

SL_LINES="$(printf '{"session_id":"x"}' | YOURPROJECT_FORCE_TTY=ttys999 bash "$SL" | wc -l | tr -d ' ')"
check "unknown tty still prints one line" "1" "$SL_LINES"

printf '→ notifications\n'
NOTIFY_LOG="$YOURPROJECT_SESSIONS_DIR/notify.log"
rm -f "$NOTIFY_LOG"

emit_notify() { # same as emit, but with notifications enabled and osascript stubbed
  printf '%s' "$1" | YOURPROJECT_FORCE_TTY="$FAKE_TTY" YOURPROJECT_NOTIFY=1 \
    YOURPROJECT_NOTIFY_CMD="cat >>$NOTIFY_LOG" bash "$HOOK"
}

# A tty with no prior state file: `prev_state` is empty, and an empty previous state is not a
# transition. Without this check every session notifies on launch — one popup per open terminal,
# all of them for nothing.
NOTIFY_TTY=ttys043
rm -f "$(state_file_for "$NOTIFY_TTY")"
: >"$NOTIFY_LOG"
printf '%s' '{"hook_event_name":"SessionStart","session_id":"s4","transcript_path":"/nonexistent","source":"startup"}' |
  YOURPROJECT_FORCE_TTY="$NOTIFY_TTY" YOURPROJECT_NOTIFY=1 YOURPROJECT_NOTIFY_CMD="cat >>$NOTIFY_LOG" bash "$HOOK"
check "a session's first event does not notify" "0" "$(wc -l <"$NOTIFY_LOG" | tr -d ' ')"

: >"$NOTIFY_LOG"

emit_notify '{"hook_event_name":"UserPromptSubmit","session_id":"s3","transcript_path":"/nonexistent"}'
check "working does not notify" "0" "$(wc -l <"$NOTIFY_LOG" | tr -d ' ')"

emit_notify '{"hook_event_name":"Stop","session_id":"s3","transcript_path":"/nonexistent","last_assistant_message":"All done."}'
check "entering idle notifies once" "1" "$(wc -l <"$NOTIFY_LOG" | tr -d ' ')"

emit_notify '{"hook_event_name":"Stop","session_id":"s3","transcript_path":"/nonexistent","last_assistant_message":"Still done."}'
check "staying idle does not re-notify" "1" "$(wc -l <"$NOTIFY_LOG" | tr -d ' ')"

# The notification renderer and the status line must agree: an excluded tty's slot is 0, and both
# have to render that as "-", not "0".
NOTIFY_EXCL_TTY=ttys361
rm -f "$(state_file_for "$NOTIFY_EXCL_TTY")" 2>/dev/null
set_excluded "$NOTIFY_EXCL_TTY"
: >"$NOTIFY_LOG"
printf '%s' '{"hook_event_name":"SessionStart","session_id":"s6","transcript_path":"/nonexistent","source":"startup"}' |
  YOURPROJECT_FORCE_TTY="$NOTIFY_EXCL_TTY" YOURPROJECT_NOTIFY=1 YOURPROJECT_NOTIFY_CMD="cat >>$NOTIFY_LOG" bash "$HOOK"
printf '%s' '{"hook_event_name":"UserPromptSubmit","session_id":"s6","transcript_path":"/nonexistent"}' |
  YOURPROJECT_FORCE_TTY="$NOTIFY_EXCL_TTY" YOURPROJECT_NOTIFY=1 YOURPROJECT_NOTIFY_CMD="cat >>$NOTIFY_LOG" bash "$HOOK"
: >"$NOTIFY_LOG"
printf '%s' '{"hook_event_name":"Stop","session_id":"s6","transcript_path":"/nonexistent","last_assistant_message":"All done."}' |
  YOURPROJECT_FORCE_TTY="$NOTIFY_EXCL_TTY" YOURPROJECT_NOTIFY=1 YOURPROJECT_NOTIFY_CMD="cat >>$NOTIFY_LOG" bash "$HOOK"
check_match "an excluded tty's notification title reads T- not T0" "$(cat "$NOTIFY_LOG")" '^T- '
clear_excluded "$NOTIFY_EXCL_TTY"
rm -f "$(state_file_for "$NOTIFY_EXCL_TTY")" 2>/dev/null

printf '→ dead slot reaping\n'
seed_slot() { # seed_slot <tty> <n> — write a slots.json entry directly, bypassing alloc_slot's lock
  jq --arg t "$1" --argjson s "$2" '.[$t] = $s' "$SLOTS_FILE" >"$SLOTS_FILE.tmp.$$" &&
    mv -f "$SLOTS_FILE.tmp.$$" "$SLOTS_FILE"
  rm -f "$SLOTS_FILE.tmp.$$" 2>/dev/null
}

# Each case resets slots.json first and stands alone — cumulative state across cases would let one
# case's reap quietly do another case's job, hiding which stub actually earned the result.
REAP_STUB_777="$YOURPROJECT_SESSIONS_DIR/reap-stub-777"
REAP_STUB_NONE="$YOURPROJECT_SESSIONS_DIR/reap-stub-none"
REAP_STUB_PARTIAL="$YOURPROJECT_SESSIONS_DIR/reap-stub-partial"
REAP_STUB_208="$YOURPROJECT_SESSIONS_DIR/reap-stub-208"
REAP_STUB_OUTSIDE="$YOURPROJECT_SESSIONS_DIR/reap-stub-outside"
REAP_STUB_FAIL="$YOURPROJECT_SESSIONS_DIR/reap-stub-fail"
mkdir -p "$REAP_STUB_777" "$REAP_STUB_NONE" "$REAP_STUB_PARTIAL" "$REAP_STUB_208" "$REAP_STUB_OUTSIDE" "$REAP_STUB_FAIL"

# A decoy live tty unrelated to any seeded entry — its presence is what makes a pass "determined",
# so every dead entry a case seeds is dead on its own merits, not because liveness was unknown.
cat >"$REAP_STUB_777/ps" <<EOF
#!/bin/sh
echo "9101 ttys777 /usr/local/bin/claude"
EOF
cat >"$REAP_STUB_777/lsof" <<EOF
#!/bin/sh
printf 'p9101\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF

# No output at all, not a nonzero exit: this is the "ps yielded nothing usable" branch of live_ttys,
# as opposed to REAP_STUB_FAIL below which is the "ps ran but failed" branch used for the hot-path case.
printf '#!/bin/sh\nexit 0\n' >"$REAP_STUB_NONE/ps"

# Two claude pids, lsof resolves only one — the resolved/total gate has to catch this even though
# pid_tty itself is non-empty, which is what distinguishes this from REAP_STUB_NONE above.
cat >"$REAP_STUB_PARTIAL/ps" <<EOF
#!/bin/sh
echo "9102 ttys778 /usr/local/bin/claude"
echo "9103 ttys779 /usr/local/bin/claude"
EOF
cat >"$REAP_STUB_PARTIAL/lsof" <<EOF
#!/bin/sh
printf 'p9102\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF

cat >"$REAP_STUB_208/ps" <<EOF
#!/bin/sh
echo "9105 ttys208 /usr/local/bin/claude"
EOF
cat >"$REAP_STUB_208/lsof" <<EOF
#!/bin/sh
printf 'p9105\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF

# A genuine claude process, fully resolved, whose cwd just isn't under this project — the tty it
# belongs to must be treated the same as a dead one for this repo's pool. Paired with a decoy that
# does resolve inside the project: an outside-repo pid alone leaves the printed live list empty, and
# reap_dead_slots treats empty the same as undetermined (by design) — without the decoy this case
# would pass with reaping silently disabled.
cat >"$REAP_STUB_OUTSIDE/ps" <<EOF
#!/bin/sh
echo "9106 ttys210 /usr/local/bin/claude"
echo "9107 ttys777 /usr/local/bin/claude"
EOF
cat >"$REAP_STUB_OUTSIDE/lsof" <<EOF
#!/bin/sh
printf 'p9106\nn/some/other/repo\np9107\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF

# Records that it ran, then fails — the sticky hot path must never even invoke ps, so the marker's
# absence is the assertion, not the exit code (a stub that merely printed nothing would look
# identical whether or not the hot path called it, and this one has to catch that).
REAP_PS_CALLED="$YOURPROJECT_SESSIONS_DIR/.reap-ps-called"
cat >"$REAP_STUB_FAIL/ps" <<EOF
#!/bin/sh
: >"$REAP_PS_CALLED"
exit 1
EOF

chmod +x "$REAP_STUB_777/ps" "$REAP_STUB_777/lsof" "$REAP_STUB_NONE/ps" \
  "$REAP_STUB_PARTIAL/ps" "$REAP_STUB_PARTIAL/lsof" "$REAP_STUB_208/ps" "$REAP_STUB_208/lsof" \
  "$REAP_STUB_OUTSIDE/ps" "$REAP_STUB_OUTSIDE/lsof" "$REAP_STUB_FAIL/ps"

# Pin live_ttys' own exit-status contract in isolation, independent of any caller: exit 1 means
# liveness could not be determined (nothing is printed), exit 0 with no output means determined
# to be empty. Callers such as reap_dead_slots and the monitor's prune logic are exercised
# separately below — this only pins what live_ttys itself reports.
PATH="$REAP_STUB_NONE:$PATH" YOURPROJECT_SKIP_PS=0 live_ttys >/dev/null 2>&1
check "live_ttys is undetermined when ps yields nothing usable" "1" "$?"
PATH="$REAP_STUB_PARTIAL:$PATH" YOURPROJECT_SKIP_PS=0 live_ttys >/dev/null 2>&1
check "live_ttys is undetermined when lsof only partially resolves" "1" "$?"
LIVE_SKIPPED_OUT="$(YOURPROJECT_SKIP_PS=1 live_ttys)"
LIVE_SKIPPED_RC=$?
check "live_ttys is determined-empty under YOURPROJECT_SKIP_PS" "0" "$LIVE_SKIPPED_RC"
check "and prints nothing" "" "$LIVE_SKIPPED_OUT"

# The failure this guards against: a fleet of sessions ends while nothing is watching, and the next
# tabs get handed numbers above the dead ones forever. A number reap that never actually reaps would
# leave ttys202 at the next-free integer (2) instead of reclaiming the dead holder's 1.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys201 1
check "a dead holder's number is reused by the next allocation" "1" \
  "$(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_777:$PATH" alloc_slot ttys202)"

# `ps` reporting nothing usable must never be read as "nobody is alive" — a version that reaped on
# empty output would free ttys201's slot here.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys201 1
check "unknown liveness never reaps" "2" \
  "$(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_NONE:$PATH" alloc_slot ttys202)"
check "the entry survives when liveness could not be determined" "1" "$(current_slot ttys201)"

# The other half of the same guarantee, reached through a different failure mode: pid_tty is
# non-empty here, so only the resolved/total check inside live_ttys — not the emptiness check above
# — is what has to refuse.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys201 1
check "a partially resolved lsof never reaps" "2" \
  "$(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_PARTIAL:$PATH" alloc_slot ttys202)"
check "the entry survives a partial lsof resolution" "1" "$(current_slot ttys201)"

# Reaping is selective, not "wipe everything not just allocated": a live holder must keep its number
# even in the same pass that reclaims a dead one, and the dead one actually going shows the pass ran
# at all (a live holder keeps its number either way, reap or no reap, so that check alone would pass
# even with reaping disabled).
printf '{}' >"$SLOTS_FILE"
seed_slot ttys201 1
seed_slot ttys208 20
YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_208:$PATH" alloc_slot ttys209 >/dev/null
check "a live holder keeps its number across another tty's allocation" "20" "$(current_slot ttys208)"
check "meanwhile the dead entry in the same pass is reaped" "" "$(current_slot ttys201)"

# The early `current_slot` return above the lock is what keeps liveness off the hot path — a ps
# that fails must never even be invoked for a tty that already holds a number.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys208 20
rm -f "$REAP_PS_CALLED"
check "the sticky hot path still returns the held number" "20" \
  "$(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_FAIL:$PATH" alloc_slot ttys208)"
check "ps is never invoked for a tty that already holds a number" "absent" "$(presence "$REAP_PS_CALLED")"

# A process can be entirely real and running, just not in this project — the cwd filter, not mere
# process existence, is what liveness means for this pool. Seeded at 1, the lowest integer, so this
# can only pass if the reap actually freed it rather than the next-free scan landing there anyway.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys210 1
check "a session whose cwd is another repo does not hold a number" "1" \
  "$(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_OUTSIDE:$PATH" alloc_slot ttys211)"
check "the outside-repo entry is gone" "" "$(current_slot ttys210)"

# End to end through the hook, not alloc_slot directly: seeded dead entries cover 1..3, so a fresh
# tty must land on the lowest freed integer (1) rather than 4 — and both the allocator's own record
# and the monitor's rendered row have to agree on it.
printf '{}' >"$SLOTS_FILE"
seed_slot ttys212 1
seed_slot ttys213 2
seed_slot ttys214 3
HOOK_REAP_TTY=ttys215
rm -f "$(state_file_for "$HOOK_REAP_TTY")"
printf '%s' '{"hook_event_name":"SessionStart","session_id":"s-reap","transcript_path":"/nonexistent","source":"startup"}' |
  PATH="$REAP_STUB_777:$PATH" YOURPROJECT_SKIP_PS=0 YOURPROJECT_FORCE_TTY="$HOOK_REAP_TTY" bash "$HOOK"
check "the hook allocates the lowest freed integer, not N+1" "1" "$(read_state_field "$HOOK_REAP_TTY" .slot)"
check "slots.json agrees with the state file" "1" "$(current_slot "$HOOK_REAP_TTY")"
OUT_REAP="$(YOURPROJECT_SKIP_PS=1 bash "$MON" --once)"
REAP_ROW_SLOT="$(printf '%s\n' "$OUT_REAP" | awk -v t="$HOOK_REAP_TTY" '$3 == t { print $2 }')"
check "the rendered row also carries the freed integer" "1" "$REAP_ROW_SLOT"

# The snapshot-before-probe ordering in alloc_slot is the entire safety argument for probing
# liveness outside the lock: a tty whose entry is written while another allocator's probe is still
# in flight was never in that allocator's snapshot, so reap_dead_slots can't touch it regardless of
# what the probe itself returns. A slow lsof holds allocator A's probe open long enough for a
# second, unstubbed allocation (B) to register mid-flight — proving A still reaps the entry that
# predates it while leaving B's fresh one alone.
REAP_STUB_SLOW="$YOURPROJECT_SESSIONS_DIR/reap-stub-slow"
mkdir -p "$REAP_STUB_SLOW"
cat >"$REAP_STUB_SLOW/ps" <<EOF
#!/bin/sh
echo "9108 ttys777 /usr/local/bin/claude"
EOF
REAP_LSOF_BEGAN="$YOURPROJECT_SESSIONS_DIR/.reap-lsof-began"
cat >"$REAP_STUB_SLOW/lsof" <<EOF
#!/bin/sh
: >"$REAP_LSOF_BEGAN"
sleep 0.3
printf 'p9108\nn$YOURPROJECT_PROJECT_ROOT\n'
EOF
chmod +x "$REAP_STUB_SLOW/ps" "$REAP_STUB_SLOW/lsof"

printf '{}' >"$SLOTS_FILE"
seed_slot ttysOLD 1
rm -f "$REAP_LSOF_BEGAN"
MIDPROBE_OUT="$YOURPROJECT_SESSIONS_DIR/.reap-midprobe-out"
(YOURPROJECT_SKIP_PS=0 PATH="$REAP_STUB_SLOW:$PATH" alloc_slot ttysA >"$MIDPROBE_OUT") &
MIDPROBE_PID=$!
# Poll for the marker lsof writes the instant it's invoked, rather than a fixed sleep: a guessed
# duration would either race under load or pad every run with slack the property doesn't need.
MIDPROBE_TRIES=0
until [[ -f "$REAP_LSOF_BEGAN" ]] || ((MIDPROBE_TRIES >= 100)); do
  sleep 0.02
  MIDPROBE_TRIES=$((MIDPROBE_TRIES + 1))
done
MIDPROBE_B_SLOT="$(YOURPROJECT_SKIP_PS=1 alloc_slot ttysB)"
check "the mid-probe tty registers while the other allocation is still in flight" "2" "$MIDPROBE_B_SLOT"
wait "$MIDPROBE_PID"
check "the mid-probe tty still holds its number once the probing allocation completes" \
  "$MIDPROBE_B_SLOT" "$(current_slot ttysB)"
check "the entry that predates the probe is still reaped" "" "$(current_slot ttysOLD)"

if ((FAILURES)); then
  printf '✗ %d check(s) failed\n' "$FAILURES" >&2
  exit 1
fi
printf '✓ all checks passed\n'
