# shellcheck shell=bash
#
# session-common.sh — shared state helpers for the concurrent session monitor.
# Sourced by the hook, the monitor, the status line, and the self-test. Never executed directly.

SESSIONS_DIR="${YOURPROJECT_SESSIONS_DIR:-${CLAUDE_PROJECT_DIR:-.}/.claude/local/sessions}"
SLOTS_FILE="$SESSIONS_DIR/slots.json"
SLOTS_LOCK="$SESSIONS_DIR/slots.lock"
ROADMAP_DIR="${YOURPROJECT_ROADMAP_DIR:-${CLAUDE_PROJECT_DIR:-.}/roadmap/tasks}"
PROJECT_ROOT="${YOURPROJECT_PROJECT_ROOT:-${CLAUDE_PROJECT_DIR:-.}}"

# A hook's subprocess has no controlling terminal — /dev/tty is unreachable and `ps -o tty=` on the
# subshell reports `??`. The tty belongs to the `claude` ancestor, so walk up until one reports it.
resolve_tty() {
  local pid="${1:-$PPID}" tty_name hops=0
  while [[ -n "$pid" && "$pid" != "0" && "$pid" != "1" ]] && ((hops < 10)); do
    tty_name="$(ps -o tty= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    if [[ -n "$tty_name" && "$tty_name" != "??" ]]; then
      printf '%s\n' "$tty_name"
      return 0
    fi
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    hops=$((hops + 1))
  done
  return 1
}

state_file_for() {
  printf '%s/%s.json\n' "$SESSIONS_DIR" "${1//\//-}"
}

exclude_marker_for() {
  printf '%s/.exclude-%s\n' "$SESSIONS_DIR" "${1//\//-}"
}

is_excluded() {
  [[ -f "$(exclude_marker_for "$1")" ]]
}

# A marker file, not a state-file field: it must outlive the SessionEnd/SessionStart cycle that
# /clear and a `claude` restart both produce, and only the tty (not any session_id) is sticky.
set_excluded() {
  mkdir -p "$SESSIONS_DIR" 2>/dev/null || return 1
  : >"$(exclude_marker_for "$1")" 2>/dev/null
}

clear_excluded() {
  rm -f "$(exclude_marker_for "$1")" 2>/dev/null
}

write_state() {
  local target tmp
  target="$(state_file_for "$1")"
  tmp="$target.tmp.$$"
  mkdir -p "$SESSIONS_DIR" 2>/dev/null || return 1
  cat >"$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  # Rename, never in-place rewrite: the monitor may read this file at any instant, and rename is
  # the only update a concurrent reader cannot observe half-finished.
  mv -f "$tmp" "$target" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

read_state_field() {
  local target
  target="$(state_file_for "$1")"
  [[ -f "$target" ]] || return 0
  jq -r "$2 // empty" "$target" 2>/dev/null
}

release_slots_lock() {
  rm -f "$SLOTS_LOCK" 2>/dev/null
}

acquire_slots_lock() {
  local deadline=$((SECONDS + 3))
  mkdir -p "$SESSIONS_DIR" 2>/dev/null || return 1
  # shlock reclaims a lock whose recorded pid is dead, in one process — hand-rolling that in shell
  # forks between the liveness check and the reclaim. Same rationale as the roadmap status writer's.
  until shlock -f "$SLOTS_LOCK" -p $$ 2>/dev/null; do
    ((SECONDS < deadline)) || return 1
    sleep 0.2
  done
}

current_slot() {
  jq -r --arg t "$1" '.[$t] // empty' "$SLOTS_FILE" 2>/dev/null
}

# Exit code is a liveness-determined contract, not a plain success/failure: 0 means the list below
# is complete, 1 means it could not be fully determined and nothing is printed — a caller must never
# mistake an empty result for "nobody is alive".
live_ttys() {
  [[ "${YOURPROJECT_SKIP_PS:-0}" == "1" ]] && return 0
  local pid_tty pid_csv cwd_map pid tty_name cwd resolved total
  # `ps` alone cannot separate this project's sessions from another project's: one machine may run
  # claude in several unrelated repos at once, and an unfiltered list renders every outsider as a
  # bogus `unknown` row. One lsof call resolves every pid's cwd at once — per-pid calls cost
  # roughly an order of magnitude more per refresh.
  pid_tty="$(ps -Ao pid=,tty=,args= 2>/dev/null |
    awk '$3 ~ /(^|\/)claude$/ && $2 != "??" { print $1" "$2 }')"
  [[ -n "$pid_tty" ]] || return 1

  pid_csv="$(printf '%s\n' "$pid_tty" | awk '{ printf "%s%s", sep, $1; sep="," }')"
  cwd_map="$(lsof -a -d cwd -p "$pid_csv" -Fpn 2>/dev/null |
    awk '/^p/ { p = substr($0, 2) } /^n/ { print p" "substr($0, 2) }')"

  # `awk 'NF'` rather than a bare `wc -l`: `printf '%s\n' ""` emits one blank line, so an empty
  # cwd_map would otherwise count as one resolved pid. This has to run before the printing loop
  # below, or a partial list escapes before the refusal.
  resolved="$(printf '%s\n' "$cwd_map" | awk 'NF { print $1 }' | sort -u | wc -l | tr -d ' ')"
  total="$(printf '%s\n' "$pid_tty" | awk 'NF' | wc -l | tr -d ' ')"
  ((resolved == total)) || return 1

  printf '%s\n' "$pid_tty" | while read -r pid tty_name; do
    [[ -n "$pid" ]] || continue
    cwd="$(printf '%s\n' "$cwd_map" |
      awk -v p="$pid" '$1 == p { $1 = ""; sub(/^ /, ""); print; exit }')"
    case "$cwd" in
      "$PROJECT_ROOT" | "$PROJECT_ROOT"/*) printf '%s\n' "$tty_name" ;;
    esac
  done
}

# Caller must hold the slots lock. snapshot/live are the pre-lock key set and pre-lock liveness
# probe (see alloc_slot) — reaping only their intersection means a tty that registered after the
# snapshot was read is invisible to this pass and can never be reaped by it, which is what closes
# the race a pre-lock probe would otherwise open: the probe missing a tab that starts a moment
# later must never cost that tab its fresh entry.
reap_dead_slots() {
  local snapshot="$1" live="$2" dead
  [[ -n "$snapshot" ]] || return 0
  [[ -n "$live" ]] || return 0
  [[ -f "$SLOTS_FILE" ]] || return 0
  dead="$(jq -n -r --arg snap "$snapshot" --arg live "$live" \
    '($snap | split("\n") | map(select(length > 0))) as $s |
     ($live | split("\n") | map(select(length > 0))) as $l |
     ($s - $l)[]' 2>/dev/null)"
  [[ -n "$dead" ]] || return 0
  jq --arg dead "$dead" '($dead | split("\n")) as $d | with_entries(select(.key as $k | ($d | index($k)) | not))' \
    "$SLOTS_FILE" >"$SLOTS_FILE.tmp.$$" 2>/dev/null &&
    mv -f "$SLOTS_FILE.tmp.$$" "$SLOTS_FILE" 2>/dev/null
  rm -f "$SLOTS_FILE.tmp.$$" 2>/dev/null
}

alloc_slot() {
  local tty_name="$1" slot snapshot="" live=""
  slot="$(current_slot "$tty_name")"
  [[ -n "$slot" ]] && { printf '%s\n' "$slot"; return 0; }

  # The snapshot and the liveness probe both run before the lock is taken: live_ttys forks ps and
  # lsof, and a full process-table scan is slow enough that serializing one per caller behind the
  # slots lock starves acquire_slots_lock's 3s deadline / 0.2s poll under concurrent cold-path
  # allocations, handing some callers an empty slot.
  # The snapshot has to be read first — anything that registers during the probe is outside it by
  # construction, so reap_dead_slots' intersection with this snapshot can never reap it.
  [[ -f "$SLOTS_FILE" ]] && snapshot="$(jq -r 'keys[]' "$SLOTS_FILE" 2>/dev/null)"
  live="$(live_ttys)" || live=""

  acquire_slots_lock || return 1
  # Creating the file under the lock, and only when it is genuinely absent: several tabs registering
  # at once against a missing slots.json would otherwise have a late arrival truncate an
  # already-written file back to {} and hand out an integer another tab is already using.
  [[ -f "$SLOTS_FILE" ]] || printf '{}' >"$SLOTS_FILE" 2>/dev/null
  slot="$(current_slot "$tty_name")"
  if [[ -z "$slot" ]]; then
    reap_dead_slots "$snapshot" "$live"
    # index(.) inside a `$used | index(.)` pipe rebinds "." to $used itself, not the range value —
    # bind the candidate to a variable first so index() searches for the right thing.
    slot="$(jq -r '[.[]] as $used | first(range(1; 100) | . as $n | select(($used | index($n)) | not))' \
      "$SLOTS_FILE" 2>/dev/null)"
    [[ -n "$slot" && "$slot" != "null" ]] || slot=1
    jq --arg t "$tty_name" --argjson s "$slot" '.[$t] = $s' "$SLOTS_FILE" >"$SLOTS_FILE.tmp.$$" 2>/dev/null &&
      mv -f "$SLOTS_FILE.tmp.$$" "$SLOTS_FILE" 2>/dev/null
    rm -f "$SLOTS_FILE.tmp.$$" 2>/dev/null
  fi
  release_slots_lock
  printf '%s\n' "$slot"
}

# Human-facing rendering of a slot value, shared by the status line and the notification renderer
# so an excluded terminal never shows `T-` in one place and `T0` in the other.
slot_label() {
  local slot="${1:-}"
  if [[ -z "$slot" ]]; then
    printf '?\n'
  elif [[ "$slot" == "0" ]]; then
    printf -- '-\n'
  else
    printf '%s\n' "$slot"
  fi
}

task_is_claimed() {
  local task="$1" f status
  for f in "$ROADMAP_DIR/$task"-*.md; do
    [[ -f "$f" ]] || continue
    status="$(grep -m1 '^status:' "$f" 2>/dev/null | sed 's/^status:[[:space:]]*//')"
    [[ "$status" == "in-dev" || "$status" == "in-review" ]] && return 0
    return 1
  done
  return 1
}

# The mtime.size cache protocol every transcript scan shares: a producer command is expensive
# (worst case a 400KB tail through several forks), an unchanged transcript is unchanged by
# definition, so a cheap fingerprint stands in for re-running it. Size rides along with mtime
# because `stat -f %m` only resolves to the second, and two writes inside the same second would
# otherwise share a cache key. <producer-fn> is called as `producer-fn <transcript>` and must
# print the (already newest-first, already deduped where that matters) scan result.
cached_scan() { # cached_scan <transcript> <cache-prefix> <producer-fn>
  local transcript="$1" prefix="$2" producer="$3" cache mtime cached_mtime result
  [[ -f "$transcript" ]] || return 0
  # BSD stat, matching the pre-existing call this one is modeled on: portability to GNU coreutils
  # is a separate, out-of-scope concern.
  mtime="$(stat -f '%m.%z' "$transcript" 2>/dev/null)" || return 0

  cache="$SESSIONS_DIR/.$prefix-${transcript##*/}"
  if [[ -f "$cache" ]]; then
    cached_mtime="$(head -n 1 "$cache" 2>/dev/null)"
    if [[ "$cached_mtime" == "$mtime" ]]; then
      tail -n +2 "$cache" 2>/dev/null
      return 0
    fi
  fi

  result="$("$producer" "$transcript" 2>/dev/null)"

  { printf '%s\n' "$mtime"; printf '%s\n' "$result"; } >"$cache.tmp.$$" 2>/dev/null &&
    mv -f "$cache.tmp.$$" "$cache" 2>/dev/null
  rm -f "$cache.tmp.$$" 2>/dev/null
  printf '%s\n' "$result"
}

# A session's own clone path recurs in nearly every line of its transcript, so an undeduped scan
# of a long session returns thousands of copies of the same id — and resolve_task() forks a
# roadmap lookup per candidate until it finds a claimed one, so an unclaimed newest id would walk
# the whole bloated list. Dedup has to happen here, inside the cached producer, not in
# resolve_task: caching the undeduped list would make every later call pay the same cost again.
_scan_candidate_tasks() {
  # `tail -r` (the obvious way to reverse) is BSD-only; the awk loop below reverses on both BSD
  # and GNU awk. It does not make `stat -f` above portable — that stays BSD-only, unaddressed here.
  tail -c 400000 "$1" 2>/dev/null |
    grep -oE 'yourproject-(feature|fix|chore)-TASK-[0-9]+' |
    grep -oE 'TASK-[0-9]+' |
    awk '{lines[NR] = $0} END { for (i = NR; i >= 1; i--) print lines[i] }' |
    awk '!seen[$0]++'
}

# Newest-first, deduped candidate task ids mentioned in a transcript, cached on the same
# mtime.size fingerprint transcript_waiting() uses — re-scanning an unchanged transcript every
# refresh is pure waste.
candidate_tasks() {
  cached_scan "$1" taskscan _scan_candidate_tasks
}

# The one shared definition of "this session's task" — used by the hook (to populate the status
# line) and the monitor (to render the TASK column) alike, so the two can no longer drift. A bare
# TASK-<N> mention is deliberately not a fallback: only a clone-path reference is an ownership
# signal. Among those, the newest reference whose roadmap status is still claimed wins — a stale
# mention of a finished task must not stick.
resolve_task() {
  local transcript="$1" candidate
  while IFS= read -r candidate; do
    [[ -n "$candidate" ]] || continue
    if task_is_claimed "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done < <(candidate_tasks "$transcript")
  return 0
}

free_slot() {
  local tty_name="$1"
  [[ -f "$SLOTS_FILE" ]] || return 0
  acquire_slots_lock || return 1
  jq --arg t "$tty_name" 'del(.[$t])' "$SLOTS_FILE" >"$SLOTS_FILE.tmp.$$" 2>/dev/null &&
    mv -f "$SLOTS_FILE.tmp.$$" "$SLOTS_FILE" 2>/dev/null
  rm -f "$SLOTS_FILE.tmp.$$" 2>/dev/null
  release_slots_lock
}

# Exclusion is a monitor-side marker the hook has to honor too, or the excluded session's next hook
# event re-acquires the number. Freeing rather than merely skipping makes this self-healing: an
# --exclude whose free_slot lost the lock leaves an entry behind, and the next hook event is the
# retry that clears it. The current_slot check runs first so the common case — nothing to free —
# skips taking the allocator lock on every single hook event of an excluded terminal.
resolve_slot() {
  local tty_name="$1"
  if is_excluded "$tty_name"; then
    [[ -n "$(current_slot "$tty_name")" ]] && free_slot "$tty_name"
    printf '0\n'
    return 0
  fi
  alloc_slot "$tty_name"
}
