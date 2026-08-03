#!/usr/bin/env bash
#
# roadmap-status.sh — the single writer for roadmap task metadata. Allocates task ids, flips
# statuses, and re-keys duplicates, each as one metadata-only commit pushed to main.
# Run from the PRIMARY checkout (single-writer rule).
#
#   roadmap-status.sh <TASK-N> <in-dev|in-review|done> [--dry-run] [--no-push] [--force]
#   roadmap-status.sh <TASK-N> "<commit label>" --file <path>   # commit-only, e.g. an existing file
#   roadmap-status.sh --create <path> [<commit label>]        # allocate an id for a new task file
#   roadmap-status.sh --rekey --file <path>                   # move a task to a fresh id
#
#   roadmap-status.sh TASK-3 in-dev                             # status + updated, commit, push
#   roadmap-status.sh --create roadmap/tasks/NEW-widen-scope.md
#
# Ids are NEVER chosen by the caller. --create takes an untracked roadmap/tasks/NEW-<slug>.md, or
# a roadmap/tasks/TASK-<N>-<slug>.md stranded by a crashed --create, declaring `id: NEW` or an id
# matching its own filename. It derives the next free id from origin/main, renames and stamps it,
# then pushes. A rejected push means another session got there first: the id is re-derived and
# the unpushed commit re-keyed before retrying, so the loser of a race allocates a fresh id
# instead of re-asserting a taken one. A local scan alone is stale the moment anyone else pushes.
# --file takes only an already-tracked task file; an untracked path is refused there too.
#
# With a status argument it edits `status:` + `updated:` and prints the re-read frontmatter as
# the proof the tracker contract requires. Transitions are checked against the current status
# (backlog/todo → in-dev → in-review → done); --force skips that check.
#
# Every write — create, rekey, or a status flip — is serialized within this checkout by a single
# lock file, so concurrent roadmap-status.sh calls sharing the primary checkout never race the
# same allocation or commit.
#
# Commits ONLY the task file(s) by explicit pathspec, so a concurrent session's staged work can
# never ride along on a metadata commit.
set -euo pipefail

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

DRY_RUN=0
NO_PUSH=0
FORCE=0
CREATE_PATH=""
REKEY=0
FILES=()
ARGS=()
TODAY="$(date +%F)"

die() {
  echo "✗ $*" >&2
  exit 1
}

run() {
  if ((DRY_RUN)); then
    echo "  would run: $*"
  else
    "$@"
  fi
}

while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --no-push) NO_PUSH=1 ;;
    --force) FORCE=1 ;;
    --rekey) REKEY=1 ;;
    --create)
      [[ $# -ge 2 ]] || die "--create needs a path"
      CREATE_PATH="$2"
      shift
      ;;
    --file)
      [[ $# -ge 2 ]] || die "--file needs a path"
      FILES+=("$2")
      shift
      ;;
    -h | --help)
      sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "unknown flag: $1" ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done

cd "$PRIMARY"

# Not guaranteed non-empty: git can fall back to deriving an author name from the OS account
# (GECOS) even when user.name is unset, so a commit can still succeed with this empty — checked
# explicitly wherever it's actually stamped, below, rather than assumed here. A newline in the
# configured name would otherwise inject extra frontmatter lines through stamp_frontmatter's
# unescaped single-line write, so it's flattened to a space up front.
ASSIGNEE="$(git config user.name || true)"
ASSIGNEE="${ASSIGNEE//$'\n'/ }"

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[[ "$BRANCH" == "main" ]] ||
  die "on '$BRANCH', not main — roadmap files are written in the primary checkout only (single-writer rule)"
[[ -f "$PRIMARY/.claude/local/port-registry.json" ]] ||
  die "no .claude/local/port-registry.json here — this looks like a task clone, not the primary checkout"
# No shell fallback: one lock implementation is the point (see acquire_lock). A fallback is a
# second, rarely-exercised place for the create-vs-reclaim race to hide, and it only ever runs on
# the machines nobody tested on. shlock ships at /usr/bin/shlock on macOS.
command -v shlock >/dev/null 2>&1 ||
  die "shlock not found — this script's allocation lock requires macOS's /usr/bin/shlock; there is no shell fallback"

frontmatter() { awk 'NR>1 && /^---$/ {exit} NR>1 {print}' "$1"; }

fm_field() {
  frontmatter "$1" | awk -v key="$2" '
    index($0, key ":") == 1 {
      sub(/^[^:]*:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }'
}

# Rewrites frontmatter keys in place: stamp_frontmatter <file> <key> <value> [<key> <value>...]
stamp_frontmatter() {
  local file="$1"
  shift
  while (($#)); do
    awk -v key="$1" -v value="$2" '
      NR == 1 && /^---$/ { fm = 1; print; next }
      fm && /^---$/ { if (!seen) print key ": " value; fm = 0; print; next }
      fm && index($0, key ":") == 1 { print key ": " value; seen = 1; next }
      { print }
    ' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
    shift 2
  done
}

fetch_origin() {
  git fetch --quiet origin main ||
    die "fetch failed — nothing was pushed; retry once the network is back"
}

# The `status:` field from origin/main's OWN copy of $1, or empty if origin has no such file yet
# (e.g. a freshly --created file that hasn't landed). frontmatter/fm_field read from a file path,
# so origin's blob is written to a scratch file first rather than reworking them to also take a
# pipe. Deliberately checks THIS FILE's published state, not "is local main as a whole fully
# published" (git merge-base --is-ancestor HEAD origin/main): local main can carry an unrelated
# unpushed commit from another session sharing this checkout while this exact flip already landed
# on origin long ago, and conversely HEAD can equal origin/main with no new commit at all if
# lefthook's pre-commit roadmap-audit hook rejected this flip's commit — is-ancestor answers both
# of those wrong.
origin_field() {
  local file="$1" key="$2" scratch
  scratch="$(mktemp "$PRIMARY/.claude/local/roadmap-status-origin.XXXXXX")"
  if git show "origin/main:$file" >"$scratch" 2>/dev/null; then
    fm_field "$scratch" "$key"
  fi
  rm -f "$scratch"
}

# Prints re-read frontmatter as the proof the tracker contract requires, then exits 0. Shared by
# the "nothing left to do here" outcomes in the already-applied branch below.
dump_and_exit() {
  frontmatter "$1" | sed 's/^/  /'
  exit 0
}

sync_with_origin() {
  fetch_origin
  if ! git merge-base --is-ancestor origin/main HEAD; then
    git rebase --quiet origin/main || {
      git rebase --abort >/dev/null 2>&1 || true
      die "rebase onto origin/main hit a conflict — another session pushed a file at the same path. Resolve it by hand, then re-run."
    }
  fi
}

# Optimistic concurrency without jitter is a thundering herd: every loser wakes, re-fetches and
# re-pushes in lockstep, and collides again. $RANDOM (not awk's srand(), which seeds from the
# clock at second resolution) differs per process, which is what simultaneous starters need.
#
# The attempt multiplier is clamped at 3: left unclamped, a racer that has already lost N times
# waits proportionally longer on attempt N+1, which is a starvation feedback loop under sustained
# contention — the racers that fall behind keep falling further behind, and they are the ones
# that go on to exhaust the retry cap. Growing backoff for the first few collisions still spreads
# a thundering herd; growth beyond that only penalizes whoever is already losing.
backoff() {
  local attempt=$1
  ((attempt > 3)) && attempt=3
  local ms=$(((RANDOM % (100 * attempt)) + 25))
  sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
}

# Every write (allocate, rekey, or status flip) must be serialized within a single checkout too:
# the single-writer rule means real sessions share one primary working tree, where two concurrent
# callers would otherwise compute the same "next free" id, or race the same commit/push, before
# either lands.
LOCK_FILE="$PRIMARY/.claude/local/roadmap-alloc.lock"
LOCK_HELD=0

# Mutual-exclusion witness for roadmap-selftest.sh only: unset by default, so normal use never
# touches these files. When ROADMAP_LOCK_WITNESS names a path, every holder appends its pid on
# acquire and removes it on release. Two pids ever present at once is a real overlap, not a
# polling artifact — both witness_enter and witness_exit only run while their caller believes it
# holds the lock, so either one finding an extra line means someone else believes the same thing
# right now.
LOCK_WITNESS="${ROADMAP_LOCK_WITNESS:-}"

witness_enter() {
  [[ -n "$LOCK_WITNESS" ]] || return 0
  if [[ -s "$LOCK_WITNESS" ]]; then
    printf 'pid %s acquired while already held by: %s\n' "$$" "$(tr '\n' ' ' <"$LOCK_WITNESS")" \
      >>"$LOCK_WITNESS.violations"
  fi
  printf '%s\n' "$$" >>"$LOCK_WITNESS"
}

# shellcheck disable=SC2329,SC2317 # only reachable via release_lock, itself only reachable via `trap` (:231).
# Two codes for one false positive: shellcheck >=0.10 flags the definition (SC2329), while older releases
# still in circulation flag each body line instead (SC2317). Both are disabled so either version stays quiet.
witness_exit() {
  [[ -n "$LOCK_WITNESS" ]] || return 0
  if (($(wc -l <"$LOCK_WITNESS" 2>/dev/null || echo 0) > 1)); then
    printf 'pid %s released while others still held: %s\n' "$$" "$(tr '\n' ' ' <"$LOCK_WITNESS")" \
      >>"$LOCK_WITNESS.violations"
  fi
  # grep -v exits 1 (not just non-matching) when EVERY line is filtered out, which is the common
  # case here (this process was the only holder), so the two steps below run unconditionally
  # rather than chained with &&.
  grep -vxF "$$" "$LOCK_WITNESS" >"$LOCK_WITNESS.tmp.$$" 2>/dev/null || true
  mv "$LOCK_WITNESS.tmp.$$" "$LOCK_WITNESS" 2>/dev/null || true
}

# shellcheck disable=SC2329,SC2317 # only reachable via `trap release_lock EXIT` (:231), which shellcheck
# does not follow. SC2317 is 0.9's spelling of the same false positive — see witness_exit above.
release_lock() {
  ((LOCK_HELD)) || return 0
  LOCK_HELD=0
  # Never remove a lock we no longer own: a waiter may have reclaimed it as stale.
  # shlock writes the ascii pid followed by a single newline, which is exactly what this
  # comparison expects.
  if [[ "$(cat "$LOCK_FILE" 2>/dev/null || true)" == "$$" ]]; then
    witness_exit
    rm -f "$LOCK_FILE" || true
  fi
}

acquire_lock() {
  # 180s, not 60s: push_allocated retries its push while THIS lock is held, so a holder losing
  # repeatedly to other checkouts pushing at the same origin can hold it for the length of its
  # own 16-attempt storm. Every attempt costs a fetch/rebase/push round trip plus its backoff, so
  # a full storm runs to sixteen times the round trip to your origin — already many seconds
  # against a local bare repo, and longer by however much the network adds against a real remote.
  # A same-checkout waiter's deadline has to outlast that, or it gives up on a peer that was
  # never stuck, only slow. Time a full storm against your own remote before shortening this.
  local deadline=$((SECONDS + 180)) owner
  # shlock(1) does the create-or-reclaim-a-dead-pid dance inside one process. Hand-rolling it in
  # shell forks between the liveness check and the reclaim, risking two processes genuinely
  # holding this lock at once.
  # shlock also requires the stale lock file's ctime (not mtime — an old mtime with a fresh ctime
  # is still refused) to be at least a second old before it will trust a dead pid enough to
  # reclaim it, so a waiter can spend one extra backoff cycle behind a lock that only just went
  # stale; the 180s deadline absorbs that.
  until shlock -f "$LOCK_FILE" -p $$ 2>/dev/null; do
    owner="$(cat "$LOCK_FILE" 2>/dev/null || true)"
    ((SECONDS < deadline)) ||
      die "another session (pid ${owner:-unknown}) has held $LOCK_FILE for over 180s; if that process is gone, remove the file"
    backoff 3
  done
  # Installed the instant the lock file is ours, before witness_enter can fail: EXIT alone is
  # enough (bash runs it whether the script exits normally, via die/set -e, or is killed by
  # SIGINT, and terminates either way — an explicit INT/TERM trap without an exit inside it
  # would instead make the script survive the signal), but only if it's in place before anything
  # between here and the caller's real work can die and skip it.
  trap release_lock EXIT
  LOCK_HELD=1
  witness_enter
}

# Every task-file path origin/main, the index, or the untracked tree knows about.
# origin/main is the authority here: a checkout-local scan is stale the moment anyone else pushes.
known_task_paths() {
  {
    git ls-tree -r --name-only origin/main -- roadmap/tasks 2>/dev/null || true
    git ls-files -- 'roadmap/tasks/*.md'
    git ls-files --others --exclude-standard -- 'roadmap/tasks/*.md'
  } | sort -u
}

# next_free_id [<exclude-path>]
# <exclude-path>, if given, is dropped before scanning: an untracked file (e.g. a crashed
# --create's stranded TASK-9999-*.md) never claimed anything by existing, so counting it would let
# whichever name it happens to carry steer the id it gets assigned. push_allocated's
# re-derivation must NOT pass one — by then the file is committed and does have to count.
next_free_id() {
  local exclude="${1:-}" paths max
  paths="$(known_task_paths)"
  [[ -z "$exclude" ]] || paths="$(printf '%s\n' "$paths" | grep -vxF "$exclude" || true)"
  max="$(printf '%s\n' "$paths" |
    sed -n 's|^roadmap/tasks/TASK-\([0-9][0-9]*\)-.*\.md$|\1|p' | sort -n | tail -1)"
  # Base 10 explicitly: a zero-padded id (TASK-0999) makes bash's arithmetic expansion parse the
  # bare number as octal, which dies on any digit that isn't valid octal (e.g. 0999).
  printf 'TASK-%d' "$((10#${max:-0} + 1))"
}

# The first OTHER file claiming $1, if any. $2 is our own path, which never counts against us.
id_claimed_elsewhere() {
  known_task_paths | grep -E "^roadmap/tasks/$1-[^/]*\.md$" | grep -vxF "$2" | head -1
}

# Pushes an allocated commit, re-keying it if the id was taken while we were committing.
# Sets ALLOCATED_PATH / ALLOCATED_ID to whatever actually landed.
push_allocated() {
  local path="$1" id="$2" slug="$3" label="$4"
  local attempt other new_id new_path
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    if git push --quiet origin main; then
      ALLOCATED_PATH="$path"
      ALLOCATED_ID="$id"
      echo "  · pushed to origin/main ($(git rev-parse --short HEAD))"
      return 0
    fi
    echo "  ! push rejected (attempt $attempt/16) — another session pushed first; re-checking $id" >&2
    backoff "$attempt"
    sync_with_origin
    other="$(id_claimed_elsewhere "$id" "$path" || true)"
    [[ -n "$other" ]] || continue
    new_id="$(next_free_id)"
    new_path="roadmap/tasks/${new_id}-${slug}.md"
    [[ -e "$new_path" ]] && die "$new_path already exists — cannot re-key; run .claude/bin/roadmap-audit.sh"
    echo "  ! $id was taken by $other — re-allocating to $new_id" >&2
    git mv -- "$path" "$new_path"
    stamp_frontmatter "$new_path" id "$new_id"
    git add -- "$new_path"
    git commit --quiet --amend --only -m "$new_id: $label" -- "$path" "$new_path"
    path="$new_path"
    id="$new_id"
  done
  die "push kept losing the race after 16 attempts. $id is committed on local main at $path and is already reserved — no other session allocating from this checkout can take it, because the allocator counts local commits too. Nothing was lost; the next roadmap-status.sh run here pushes it."
}

# Retries a plain status-flip (or --file commit-only) push, same 5-attempt backoff as the rest of
# this script. Deliberately NOT merged with push_allocated: that one re-keys ids on collision,
# which a status flip never needs to do — its die message is honest and guard-compatible instead
# of naming a raw git command bash-guard.sh would reject (see the "already applied" branch below,
# which re-publishes exactly this way instead of just reporting "nothing to do").
# <retry_hint> is a human-readable instruction for re-running whatever actually got this commit
# here — a status flip and the --file commit-only path resolve $label differently (a status word
# vs. a free-form commit label), so a single hardcoded "roadmap-status.sh <id> <label>" is wrong
# for one of the two callers; each call site names its own accurate retry command instead.
# push_status_commit <id> <label> <retry_hint>
push_status_commit() {
  local id="$1" label="$2" retry_hint="$3" attempt
  for attempt in 1 2 3 4 5; do
    sync_with_origin
    if git push --quiet origin main; then
      echo "  · pushed to origin/main ($(git rev-parse --short HEAD))"
      return 0
    fi
    echo "  ! push rejected (attempt $attempt/5) — another session pushed first; rebasing" >&2
    backoff "$attempt"
  done
  die "push kept losing the race after 5 attempts — $id's $label flip is committed on local main. Nothing was lost: $retry_hint to retry the push."
}

report_and_push() {
  local path="$1" id="$2" slug="$3" label="$4"
  echo "→ $id: $label"
  git --no-pager diff --stat HEAD~1 HEAD -- "$path" | sed 's/^/  /'
  echo "→ frontmatter re-read from disk (proof):"
  frontmatter "$path" | sed 's/^/  /'
  echo "  · committed $(git rev-parse --short HEAD)"
  if ((NO_PUSH)); then
    echo "  ! push skipped (--no-push) — an unpushed id is invisible to every other session and WILL be re-allocated" >&2
    ALLOCATED_PATH="$path"
    ALLOCATED_ID="$id"
    return 0
  fi
  push_allocated "$path" "$id" "$slug" "$label"
  if [[ "$ALLOCATED_PATH" != "$path" ]]; then
    echo "→ final frontmatter re-read from disk (proof):"
    frontmatter "$ALLOCATED_PATH" | sed 's/^/  /'
  fi
  echo "→ allocated $ALLOCATED_ID  ($ALLOCATED_PATH)"
}

create_mode() {
  local src="$CREATE_PATH" base slug own_id declared id target label
  label="${ARGS[0]:-create task}"
  [[ -f "$src" ]] || die "$src does not exist"
  base="${src##*/}"
  [[ "$src" == "roadmap/tasks/$base" ]] ||
    die "$src is not directly under roadmap/tasks/"
  # A crashed --create can strand an untracked file that already got id-stamped and renamed off
  # NEW-, with no repair path otherwise, since --rekey refuses anything untracked. Accepting that
  # shape here is safe because this script always re-allocates a fresh id below — the caller
  # still never gets to pick one, whichever name the file arrives under.
  if [[ "$base" =~ ^NEW-([a-z0-9]+(-[a-z0-9]+)*)\.md$ ]]; then
    slug="${BASH_REMATCH[1]}"
    own_id="NEW"
  elif [[ "$base" =~ ^(TASK-[0-9]+)-([a-z0-9]+(-[a-z0-9]+)*)\.md$ ]]; then
    own_id="${BASH_REMATCH[1]}"
    slug="${BASH_REMATCH[2]}"
  else
    die "a new task file is named roadmap/tasks/NEW-<slug>.md (lowercase words, hyphens), or roadmap/tasks/TASK-<N>-<slug>.md if a crashed --create stranded one already stamped — got '$base'. The id is allocated by this script, never by the caller."
  fi
  ! git ls-files --error-unmatch -- "$src" >/dev/null 2>&1 ||
    die "$src is already tracked — --create takes a brand-new, untracked file (use --rekey for a tracked one)"
  declared="$(fm_field "$src" id)"
  [[ -n "$declared" ]] || die "$src has no id: field in its frontmatter"
  # The id is always re-allocated below (next_free_id excludes $src from its own scan, so nothing
  # declared here — or named in the filename — can steer what it computes). This check catches a
  # different thing: the copy-paste mistake of hand-picking an id anyway. Only NEW or the file's
  # own name is accepted.
  if [[ "$own_id" == "NEW" ]]; then
    [[ "$declared" == "NEW" ]] ||
      die "$src declares id: $declared — a file passed to --create must carry id: NEW; this script assigns the real one"
  else
    [[ "$declared" == "NEW" || "$declared" == "$own_id" ]] ||
      die "$src declares id: $declared but its filename says $own_id — declare id: $own_id (or id: NEW) instead"
  fi
  [[ -n "$(fm_field "$src" status)" ]] || die "$src has no status: field in its frontmatter"

  if ((DRY_RUN)); then
    fetch_origin
  else
    acquire_lock
    sync_with_origin
  fi
  id="$(next_free_id "$src")"
  target="roadmap/tasks/${id}-${slug}.md"
  [[ -e "$target" ]] &&
    die "$target already exists but $id scanned as free — run .claude/bin/roadmap-audit.sh"

  local claims_in_dev=0
  [[ "$(fm_field "$src" status)" == "in-dev" ]] && claims_in_dev=1

  if ((DRY_RUN)); then
    echo "  would allocate $id, move $src to $target, and commit it as \"$id: $label\""
    ((claims_in_dev)) && echo "  would set assignee: $ASSIGNEE in $target"
    exit 0
  fi

  if ((claims_in_dev)); then
    [[ -n "$ASSIGNEE" ]] ||
      die "git config user.name is empty — set it before claiming a task (roadmap-status.sh stamps it as the claim's assignee)"
  fi

  mv "$src" "$target"
  stamp_frontmatter "$target" id "$id" updated "$TODAY"
  ((claims_in_dev)) && stamp_frontmatter "$target" assignee "$ASSIGNEE"
  git add -- "$target"
  git commit --quiet -m "$id: $label" -- "$target"
  report_and_push "$target" "$id" "$slug" "$label"
}

rekey_mode() {
  local src base old_id slug new_id new_path refs
  ((${#FILES[@]} == 1)) || die "--rekey re-keys exactly one file — name it with --file"
  src="${FILES[0]}"
  [[ -f "$src" ]] || die "$src does not exist"
  base="${src##*/}"
  [[ "$src" == "roadmap/tasks/$base" ]] || die "$src is not directly under roadmap/tasks/"
  [[ "$base" =~ ^(TASK-[0-9]+)-([a-z0-9]+(-[a-z0-9]+)*)\.md$ ]] ||
    die "--rekey takes an existing roadmap/tasks/TASK-<N>-<slug>.md — got '$base'"
  old_id="${BASH_REMATCH[1]}"
  slug="${BASH_REMATCH[2]}"
  git ls-files --error-unmatch -- "$src" >/dev/null 2>&1 ||
    die "$src is not tracked — --rekey moves an already-committed task file; use --create for a new one"

  if ((DRY_RUN)); then
    fetch_origin
  else
    acquire_lock
    sync_with_origin
  fi
  new_id="$(next_free_id)"
  new_path="roadmap/tasks/${new_id}-${slug}.md"
  [[ -e "$new_path" ]] && die "$new_path already exists — run .claude/bin/roadmap-audit.sh"

  if ((DRY_RUN)); then
    echo "  would move $src to $new_path, stamp id: $new_id, and commit it as \"$new_id: re-key from $old_id\""
    exit 0
  fi

  git mv -- "$src" "$new_path"
  stamp_frontmatter "$new_path" id "$new_id" updated "$TODAY"
  # git mv staged the deletion of $src already; re-adding it would abort under `set -e`.
  git add -- "$new_path"
  git commit --quiet -m "$new_id: re-key from $old_id" -- "$src" "$new_path"
  report_and_push "$new_path" "$new_id" "$slug" "re-key from $old_id"

  refs="$(grep -rlE "^(depends_on|parent):.*${old_id}([^0-9]|\$)" roadmap/tasks/ 2>/dev/null | grep -vxF "$ALLOCATED_PATH" || true)"
  if [[ -n "$refs" ]]; then
    echo "  ! $old_id is still referenced by:" >&2
    printf '%s\n' "$refs" | sed 's/^/    /' >&2
    echo "  ! check their depends_on/parent by hand — re-keying does not rewrite references." >&2
  fi
}

if [[ -n "$CREATE_PATH" ]]; then
  ((REKEY)) && die "--create and --rekey are different jobs; run one at a time"
  ((${#FILES[@]} == 0)) || die "--create takes its path as the flag argument, not --file"
  ((${#ARGS[@]} <= 1)) || die "unexpected extra argument: ${ARGS[1]}"
  create_mode
  exit 0
fi

if ((REKEY)); then
  ((${#ARGS[@]} == 0)) || die "--rekey takes no positional arguments; name the file with --file"
  rekey_mode
  exit 0
fi

ID="${ARGS[0]:-}"
LABEL="${ARGS[1]:-}"
((${#ARGS[@]} <= 2)) || die "unexpected extra argument: ${ARGS[2]}"

[[ -n "$ID" && -n "$LABEL" ]] ||
  die "Usage: roadmap-status.sh <TASK-N> <in-dev|in-review|done|label> [--file <path>]... [--dry-run] [--no-push] [--force]"

ID="$(printf '%s' "$ID" | tr '[:lower:]' '[:upper:]')"
[[ "$ID" =~ ^TASK-[0-9]+$ ]] || die "'$ID' is not a task id like TASK-3"

legal_from() {
  case "$1" in
    in-dev) echo "backlog todo" ;;
    in-review) echo "in-dev" ;;
    done) echo "in-review" ;;
  esac
}

IS_STATUS=0
if [[ "$LABEL" == "in-dev" || "$LABEL" == "in-review" || "$LABEL" == "done" ]]; then
  IS_STATUS=1
fi

# A status flip's file resolution (the glob lookup and the tracked/exists checks just below) has
# to happen under the lock too, not only the stamp at the bottom: a concurrent --rekey's `git mv`
# in this same checkout can land between the glob and the stamp, so the resolution done outside
# the lock can no longer be trusted by the time the write happens.
((IS_STATUS && !DRY_RUN)) && acquire_lock

if ((!${#FILES[@]})); then
  while IFS= read -r match; do FILES+=("$match"); done < <(
    git ls-files "roadmap/tasks/${ID}-*.md"
    git ls-files --others --exclude-standard "roadmap/tasks/${ID}-*.md"
  )
  ((${#FILES[@]})) ||
    die "no task file matching roadmap/tasks/${ID}-*.md — if it was re-keyed to a new id, look it up there instead; otherwise allocate a new one with --create"
  ((${#FILES[@]} == 1)) ||
    die "$ID matches several files, name them with --file:"$'\n'"$(printf '  %s\n' "${FILES[@]}")"$'\n'"  (repair one with: roadmap-status.sh --rekey --file <path>)"
fi

for f in "${FILES[@]}"; do
  [[ -f "$f" ]] || die "$f does not exist"
  [[ "$f" == roadmap/* ]] || die "$f is outside roadmap/ — this script commits tracker metadata only"
  # This path only ever edits an already-allocated task file — an untracked one means the
  # caller is naming its own id (e.g. a hand-written roadmap/tasks/TASK-5-dup.md), which this
  # script never permits: use --create to have it allocate a fresh one instead.
  git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 ||
    die "$f is untracked — ids are never chosen by the caller; allocate one with --create instead"
done

if ((IS_STATUS)); then
  ((${#FILES[@]} == 1)) || die "a status flip touches exactly one task file, got ${#FILES[@]}"
  FILE="${FILES[0]}"

  # Lock already acquired above, before the file resolution and checks — see the comment there.
  CURRENT="$(fm_field "$FILE" status)"
  [[ -n "$CURRENT" ]] || die "$FILE has no status: field in its frontmatter"

  if [[ "$CURRENT" == "$LABEL" ]]; then
    # Locally applied is not the same as published: a prior run here may have committed this
    # flip and then lost every push attempt (or run with --no-push), stranding it on local main
    # where no other session can see it. fetch_origin does real network I/O and does write
    # refs/objects, but it never touches the working tree or roadmap files/git history, so it's
    # still safe to run under --dry-run before deciding what "nothing to do" actually means — a
    # --dry-run status flip now legitimately reaches the network where it previously didn't,
    # which is an intentional consequence of needing real origin state to answer this accurately.
    fetch_origin
    if [[ "$(origin_field "$FILE" status)" == "$LABEL" ]]; then
      echo "· $ID is already $LABEL — nothing to do"
      echo "→ frontmatter re-read from disk (proof):"
      dump_and_exit "$FILE"
    fi
    # $FILE reading back as $LABEL doesn't mean a commit ever happened: a rejected pre-commit
    # hook (e.g. lefthook's roadmap-audit) can leave the working tree stamped with the new
    # status while HEAD never moved, which is exactly the same state fetch_origin just showed us
    # ("locally applied" but not on origin) — see origin_field's comment. git status is the only
    # way to tell those two apart; committing first here (with the same message convention every
    # other flip in this script uses) is what makes push_status_commit's push actually carry the
    # change, instead of silently no-op'ing against an unmoved HEAD ("Everything up-to-date")
    # while origin keeps the OLD status and this script reports success anyway.
    if [[ -n "$(git status --porcelain -- "$FILE")" ]]; then
      echo "· $ID has an uncommitted change in the working tree — committing it"
      if ((DRY_RUN)); then
        echo "  would commit \"$ID: $LABEL\" -- $FILE and push it to origin/main"
        echo "→ frontmatter re-read from disk (proof):"
        dump_and_exit "$FILE"
      fi
      git add -- "$FILE"
      git commit --quiet -m "$ID: $LABEL" -- "$FILE"
      echo "  · committed $(git rev-parse --short HEAD)"
      if ((NO_PUSH)); then
        echo "  · push skipped (--no-push) — the flip stays local"
        echo "→ frontmatter re-read from disk (proof):"
        dump_and_exit "$FILE"
      fi
      push_status_commit "$ID" "$LABEL" "run 'roadmap-status.sh $ID $LABEL' again from this checkout"
      echo "→ frontmatter re-read from disk (proof):"
      dump_and_exit "$FILE"
    fi
    echo "· $ID is already $LABEL locally, but that flip never reached origin/main — publishing it"
    if ((DRY_RUN)); then
      echo "  would push HEAD ($(git rev-parse --short HEAD)) to origin/main"
      echo "→ frontmatter re-read from disk (proof):"
      dump_and_exit "$FILE"
    fi
    if ((NO_PUSH)); then
      echo "  · push skipped (--no-push) — the flip stays local"
      echo "→ frontmatter re-read from disk (proof):"
      dump_and_exit "$FILE"
    fi
    push_status_commit "$ID" "$LABEL" "run 'roadmap-status.sh $ID $LABEL' again from this checkout"
    echo "→ frontmatter re-read from disk (proof):"
    dump_and_exit "$FILE"
  elif [[ " $(legal_from "$LABEL") " != *" $CURRENT "* ]]; then
    ((FORCE)) ||
      die "$ID is '$CURRENT'; only $(legal_from "$LABEL") may become '$LABEL' — pass --force to flip anyway"
    echo "  ! illegal flip $CURRENT → $LABEL forced" >&2
  fi

  if ((DRY_RUN)); then
    echo "  would set status: $LABEL and updated: $TODAY in $FILE"
    [[ "$LABEL" == "in-dev" ]] && echo "  would set assignee: $ASSIGNEE in $FILE"
    echo "  would commit \"$ID: $LABEL\" and push it to origin/main"
    exit 0
  fi
  [[ "$LABEL" == "in-dev" && -z "$ASSIGNEE" ]] &&
    die "git config user.name is empty — set it before claiming a task (roadmap-status.sh stamps it as the claim's assignee)"
  stamp_frontmatter "$FILE" status "$LABEL" updated "$TODAY"
  [[ "$LABEL" == "in-dev" ]] && stamp_frontmatter "$FILE" assignee "$ASSIGNEE"
fi

# Every write through this script — create, rekey, or a status flip — serializes on the same
# lock: a --create computing "next free" and a status flip's commit both touch this checkout's
# .git index, so either pairing races the other without it. A status flip already took it above,
# before its file resolution; skip re-acquiring here or shlock would block this same process
# forever.
((DRY_RUN || LOCK_HELD)) || acquire_lock

if [[ -z "$(git status --porcelain -- "${FILES[@]}")" ]]; then
  die "no pending change in ${FILES[*]} — nothing to commit"
fi

echo "→ $ID: $LABEL"
git --no-pager diff --stat HEAD -- "${FILES[@]}" | sed 's/^/  /'

echo "→ frontmatter re-read from disk (proof):"
for f in "${FILES[@]}"; do frontmatter "$f" | sed 's/^/  /'; done

# Pathspec commit: only these files land, whatever else another session left staged.
run git add -- "${FILES[@]}"
run git commit --quiet -m "$ID: $LABEL" -- "${FILES[@]}"
((DRY_RUN)) || echo "  · committed $(git rev-parse --short HEAD)"

if ((NO_PUSH)); then
  echo "  · push skipped (--no-push)"
  exit 0
fi

if ((DRY_RUN)); then
  echo "  would run: git fetch origin main && git rebase origin/main && git push origin main"
  exit 0
fi

# This site is shared by a real status flip and the --file commit-only mode: in the latter,
# $LABEL is a free-form commit label, not a status word, so "roadmap-status.sh $ID $LABEL" would
# be the wrong retry instruction there (it'd resolve the id glob, see a non-status label, and die
# with "no pending change ... nothing to commit"). Each mode gets its own accurate retry hint.
if ((IS_STATUS)); then
  push_status_commit "$ID" "$LABEL" "run 'roadmap-status.sh $ID $LABEL' again from this checkout"
else
  push_status_commit "$ID" "$LABEL" "re-running this same --file command won't help — the commit already landed on local main and there's nothing left to re-commit. Instead, run any other 'roadmap-status.sh <some-other-id> <status>' status flip from this checkout: sync_with_origin's rebase-before-push carries this stranded commit along when it rebases and pushes, or just wait for one to happen"
fi
