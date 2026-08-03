#!/usr/bin/env bash
#
# close-out.sh — tear down a merged task branch: delete it locally and on origin,
# remove its clone, and free its port block. Run from the PRIMARY checkout.
#
#   close-out.sh <TASK-N|branch> [--dry-run] [--force] [--keep-clone] [--keep-remote]
#
# Refuses unless the branch is provably merged into main. Squash merges — the
# repo's merge style — leave no ancestry, so `git branch --merged` never reports
# them; the probe below replays the branch as a single commit and asks git cherry
# whether that patch is already upstream.
#
# Roadmap status is deliberately out of scope: `status: done` is an agent write
# that carries the re-read proof the tracker contract requires.
set -euo pipefail

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REGISTRY="$PRIMARY/.claude/local/port-registry.json"

DRY_RUN=0
FORCE=0
KEEP_CLONE=0
KEEP_REMOTE=0
TARGET=""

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

ancestor_pids() {
  local pid=$$ ppid
  echo "$pid"
  while :; do
    ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    [[ -n "$ppid" && "$ppid" != "1" && "$ppid" != "$pid" ]] || break
    echo "$ppid"
    pid="$ppid"
  done
}

find_clone_pids() {
  local path=$1 exclude
  # -d cwd only reads each process's cwd fd; `lsof +D` walks the whole tree
  # (including node_modules) on every close-out and is ruinously slow here.
  # Excludes this script's own ancestor chain: an invoking shell parked inside
  # the clone would otherwise make the guard permanently unclearable, and
  # --force would TERM/KILL the very shell that ran close-out.sh.
  exclude="$(ancestor_pids | paste -sd'|' -)"
  lsof -nP -d cwd -Fpn 2>/dev/null | awk -v path="$path" '
    /^p/ { pid = substr($0, 2); next }
    /^n/ {
      name = substr($0, 2)
      if (name == path || index(name, path "/") == 1) print pid
    }
  ' | grep -vE "^(${exclude:-NOMATCH})$" || true
}

reap_pids() {
  local pids=$1 pid
  local -a live=()
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && live+=("$pid")
  done <<<"$pids"
  ((${#live[@]})) || return 0

  if ((DRY_RUN)); then
    echo "  would send TERM then KILL to ${#live[@]} process(es): ${live[*]}"
    return 0
  fi

  echo "  · sending TERM to ${#live[@]} process(es): ${live[*]}"
  kill -TERM "${live[@]}" 2>/dev/null || true
  sleep 2

  local -a survivors=()
  for pid in "${live[@]}"; do
    kill -0 "$pid" 2>/dev/null && survivors+=("$pid")
  done
  if ((${#survivors[@]})); then
    echo "  ! killing ${#survivors[@]} survivor(s): ${survivors[*]}"
    kill -KILL "${survivors[@]}" 2>/dev/null || true
  fi
}

while (($#)); do
  case "$1" in
    --dry-run)     DRY_RUN=1 ;;
    --force)       FORCE=1 ;;
    --keep-clone)  KEEP_CLONE=1 ;;
    --keep-remote) KEEP_REMOTE=1 ;;
    -h|--help)
      sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "unknown flag: $1" ;;
    *)
      [[ -z "$TARGET" ]] || die "expected one branch or task id, got '$TARGET' and '$1'"
      TARGET="$1"
      ;;
  esac
  shift
done

[[ -n "$TARGET" ]] || die "Usage: close-out.sh <TASK-N|branch> [--dry-run] [--force] [--keep-clone] [--keep-remote]"

cd "$PRIMARY"

resolve_branch() {
  local arg=$1 id matches count
  if git show-ref --quiet --verify "refs/heads/$arg" ||
    git show-ref --quiet --verify "refs/remotes/origin/$arg"; then
    printf '%s' "$arg"
    return
  fi
  if [[ "$arg" == */* ]]; then
    printf '%s' "$arg"
    return
  fi
  id="$(printf '%s' "$arg" | tr '[:lower:]' '[:upper:]')"
  [[ "$id" =~ ^TASK-[0-9]+$ ]] || die "'$arg' is neither an existing branch nor a task id like TASK-3"
  matches="$(git for-each-ref --format='%(refname:short)' refs/heads refs/remotes/origin |
    sed 's|^origin/||' | grep -E "^(feature|fix)/${id}-" | sort -u || true)"
  count="$(printf '%s' "$matches" | grep -c . || true)"
  ((count)) || die "no branch found for $id (looked for feature/${id}-* and fix/${id}-*)"
  ((count == 1)) || die "$id matches several branches — name one explicitly:"$'\n'"$matches"
  printf '%s' "$matches"
}

echo "→ Fetching origin"
git fetch --quiet --prune origin || echo "  · fetch failed; falling back to local refs" >&2

BRANCH="$(resolve_branch "$TARGET")"
[[ "$BRANCH" != "main" ]] || die "refusing to delete main"
[[ "$(git rev-parse --abbrev-ref HEAD)" != "$BRANCH" ]] ||
  die "$BRANCH is checked out here — 'git checkout main' first"

LOCAL_EXISTS=0
REMOTE_EXISTS=0
if git show-ref --quiet --verify "refs/heads/$BRANCH"; then LOCAL_EXISTS=1; fi
if git show-ref --quiet --verify "refs/remotes/origin/$BRANCH"; then REMOTE_EXISTS=1; fi
((LOCAL_EXISTS || REMOTE_EXISTS)) || die "$BRANCH exists neither locally nor on origin — nothing to close out"

if ((LOCAL_EXISTS)); then TIP_REF="$BRANCH"; else TIP_REF="origin/$BRANCH"; fi
TIP="$(git rev-parse "$TIP_REF")"

INTEGRATION_REFS=()
if git show-ref --quiet --verify refs/heads/main; then INTEGRATION_REFS+=(main); fi
if git show-ref --quiet --verify refs/remotes/origin/main; then INTEGRATION_REFS+=(origin/main); fi
((${#INTEGRATION_REFS[@]})) || die "no main branch to check against"

merged_into() {
  local ref=$1 base tree probe
  git merge-base --is-ancestor "$TIP" "$ref" && return 0
  base="$(git merge-base "$ref" "$TIP")" || return 1
  tree="$(git rev-parse "${TIP}^{tree}")"
  probe="$(git commit-tree "$tree" -p "$base" -m close-out-squash-probe)"
  [[ "$(git cherry "$ref" "$probe")" == -* ]]
}

pr_merged() {
  local number
  command -v gh >/dev/null || return 1
  number="$(gh pr list --head "$BRANCH" --state merged --limit 1 --json number --jq '.[0].number' 2>/dev/null || true)"
  [[ -n "$number" && "$number" != "null" ]]
}

EVIDENCE=""
for ref in "${INTEGRATION_REFS[@]}"; do
  if merged_into "$ref"; then
    EVIDENCE="its patch is already in $ref"
    break
  fi
done
if [[ -z "$EVIDENCE" ]] && pr_merged; then
  EVIDENCE="GitHub reports its PR merged"
fi

if [[ -z "$EVIDENCE" ]]; then
  ((FORCE)) || die "$BRANCH is not merged into ${INTEGRATION_REFS[*]} — pass --force to delete it anyway"
  EVIDENCE="NOT merged — proceeding under --force"
fi

echo "→ $BRANCH @ ${TIP:0:7} — $EVIDENCE"
if ((DRY_RUN)); then echo "  (dry run — nothing will be deleted)"; fi

CLONE_PATH=""
BLOCK=""
if [[ -f "$REGISTRY" ]] && command -v jq >/dev/null; then
  IFS=$'\t' read -r BLOCK CLONE_PATH < <(jq -r --arg br "$BRANCH" \
    '.blocks | to_entries[] | select(.value.branch == $br) | "\(.key)\t\(.value.path)"' \
    "$REGISTRY" | head -1) || true
fi
if [[ -z "$CLONE_PATH" ]]; then
  SLUG="$(printf '%s' "$BRANCH" | tr '/ ' '--' | tr -cd '[:alnum:]-_')"
  CANDIDATE="$PRIMARY/../$(basename "$PRIMARY")-${SLUG}"
  if [[ -d "$CANDIDATE" ]]; then CLONE_PATH="$(cd "$CANDIDATE" && pwd -P)"; fi
fi

if [[ -n "$CLONE_PATH" && -d "$CLONE_PATH" ]] && ((!KEEP_CLONE)); then
  # pwd -P (not pwd): lsof reports each process's physical cwd, so a symlink
  # anywhere in CLONE_PATH would otherwise make find_clone_pids match nothing.
  CLONE_PATH="$(cd "$CLONE_PATH" && pwd -P)"
  LIVE_PIDS="$(find_clone_pids "$CLONE_PATH")"
  SKIP_REASON=""
  if [[ "$CLONE_PATH" == "$PRIMARY" ]]; then
    SKIP_REASON="it IS the primary checkout"
  elif [[ "$(git -C "$CLONE_PATH" rev-parse --show-toplevel 2>/dev/null)" != "$CLONE_PATH" ]]; then
    SKIP_REASON="it is not the root of a git clone"
  elif [[ "$(git -C "$CLONE_PATH" rev-parse --abbrev-ref HEAD)" != "$BRANCH" ]]; then
    SKIP_REASON="it is on $(git -C "$CLONE_PATH" rev-parse --abbrev-ref HEAD), not $BRANCH"
  elif [[ -n "$(git -C "$CLONE_PATH" status --porcelain)" ]]; then
    SKIP_REASON="it has uncommitted changes"
  elif [[ "$(git -C "$CLONE_PATH" rev-parse HEAD)" != "$TIP" ]]; then
    SKIP_REASON="its HEAD ($(git -C "$CLONE_PATH" rev-parse --short HEAD)) is not the merged tip — unpushed work"
  elif [[ -n "$LIVE_PIDS" ]]; then
    PID_COUNT="$(printf '%s\n' "$LIVE_PIDS" | grep -c .)"
    SKIP_REASON="$PID_COUNT process(es) still running with cwd under it"
  fi
  if [[ -n "$SKIP_REASON" ]] && ((!FORCE)); then
    echo "  ! keeping $CLONE_PATH: $SKIP_REASON (--force overrides)" >&2
    KEEP_CLONE=1
  elif [[ -n "$LIVE_PIDS" ]]; then
    reap_pids "$LIVE_PIDS"
  fi
fi

echo "→ Tearing down"
if [[ -n "$BLOCK" ]] && ((!KEEP_CLONE)); then
  if ((DRY_RUN)); then
    bash "$PRIMARY/.claude/bin/stack.sh" free "$BLOCK" --dry-run
  else
    bash "$PRIMARY/.claude/bin/stack.sh" free "$BLOCK"
  fi
  echo "  · port block $BLOCK freed"
fi
if [[ -n "$CLONE_PATH" && -d "$CLONE_PATH" ]] && ((!KEEP_CLONE)); then
  run rm -rf "$CLONE_PATH"
  echo "  · clone $CLONE_PATH removed"
fi
if ((REMOTE_EXISTS && !KEEP_REMOTE)); then
  run git push --quiet origin --delete "$BRANCH"
  echo "  · origin/$BRANCH deleted"
fi
if ((LOCAL_EXISTS)); then
  run git branch -D "$BRANCH"
  echo "  · local $BRANCH deleted"
fi

cat <<DONE

✓ $BRANCH closed out.
  Restore the branch if this was a mistake: git branch $BRANCH $TIP
DONE
