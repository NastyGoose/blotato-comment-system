#!/usr/bin/env bash
#
# roadmap-audit.sh — read-only integrity check on the roadmap task files.
#
#   roadmap-audit.sh                 # full audit: tracked + staged + untracked task files
#   roadmap-audit.sh --fetch         # fetch origin/main first and audit its tree as well
#   roadmap-audit.sh --tracked-only  # narrowed audit — see below; composable with --fetch
#
# Reports, and exits 1 on, any of:
#   · an id claimed by more than one file  — the failure mode task-id collisions leave behind
#   · a file whose `id:` frontmatter disagrees with its filename
#   · a stray roadmap/tasks/NEW-<slug>.md — a task written but never allocated an id
#   · a filename outside the TASK-<N>-<slug>.md grammar
#
# The duplicate-id check spans origin/main under --fetch. Under --fetch, the id:/filename
# mismatch check and the unassigned-claimed-task check both also read files that exist only on
# origin/main (via `git show`), so they too span the fetched tree; without --fetch they only see
# files present in this checkout.
#
# Duplicate ids, an id:/filename disagreement, and a grammar-violating filename are defects, and
# all three are properties of files git already tracks or has staged — --tracked-only still
# catches them. An untracked NEW-*.md is different: it is the expected, transient shape of a task
# mid-`roadmap-status.sh --create` (the followups/roadmap-task skills write it before --create
# allocates and renames it), and on a checkout shared by several concurrent sessions it can be
# sitting untracked at any moment for a change that has nothing to do with the commit underway. So
# --tracked-only (used at pre-commit) drops the untracked-file scan entirely and never reports a
# stray NEW-*.md unless it is tracked or staged; only the full, on-demand audit does.
set -euo pipefail

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$PRIMARY"

die() {
  echo "✗ $*" >&2
  exit 1
}

FETCH=0
TRACKED_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --fetch) FETCH=1 ;;
    --tracked-only) TRACKED_ONLY=1 ;;
    *)
      echo "usage: roadmap-audit.sh [--fetch] [--tracked-only]" >&2
      exit 1
      ;;
  esac
done

((FETCH)) && { git fetch --quiet origin main || die "fetch failed — check the network and retry"; }

paths() {
  {
    ((FETCH)) && { git ls-tree -r --name-only origin/main -- roadmap/tasks 2>/dev/null || true; }
    git ls-files -- 'roadmap/tasks/*.md'
    ((TRACKED_ONLY)) || git ls-files --others --exclude-standard -- 'roadmap/tasks/*.md'
  } | sort -u
}

ALL="$(paths)"
[[ -n "$ALL" ]] || { echo "✗ no task files under roadmap/tasks/" >&2; exit 1; }

problems=0

DUPES="$(printf '%s\n' "$ALL" |
  sed -n 's|^roadmap/tasks/\(TASK-[0-9][0-9]*\)-.*\.md$|\1|p' |
  sort | uniq -d)"
if [[ -n "$DUPES" ]]; then
  problems=1
  echo "✗ ids claimed by more than one file:" >&2
  for id in $DUPES; do
    echo "  $id" >&2
    printf '%s\n' "$ALL" | grep -E "^roadmap/tasks/$id-[^/]*\.md$" | sed 's/^/    /' >&2
  done
  echo "  repair one side with: .claude/bin/roadmap-status.sh --rekey --file <path>" >&2
fi

MISNAMED="$(printf '%s\n' "$ALL" | grep -vE '^roadmap/tasks/(TASK-[0-9]+|NEW)-[a-z0-9]+(-[a-z0-9]+)*\.md$' || true)"
if [[ -n "$MISNAMED" ]]; then
  problems=1
  echo "✗ filenames outside the TASK-<N>-<slug>.md grammar:" >&2
  printf '%s\n' "$MISNAMED" | sed 's/^/  /' >&2
fi

STRAY="$(printf '%s\n' "$ALL" | grep -E '^roadmap/tasks/NEW-' || true)"
if [[ -n "$STRAY" ]]; then
  problems=1
  echo "✗ task files still awaiting an id:" >&2
  printf '%s\n' "$STRAY" | sed 's/^/  /' >&2
  echo "  allocate one with: .claude/bin/roadmap-status.sh --create <path>" >&2
fi

MISMATCH=""
UNASSIGNED=""
unchecked=0
while IFS= read -r f; do
  if [[ -f "$f" ]]; then
    content="$(cat "$f")"
  elif ((FETCH)) && git cat-file -e "origin/main:$f" 2>/dev/null; then
    content="$(git show "origin/main:$f")"
  else
    unchecked=$((unchecked + 1))
    continue
  fi

  base="${f##*/}"
  if [[ "$base" =~ ^(TASK-[0-9]+)- ]]; then
    declared="$(awk 'NR>1 && /^---$/ {exit} NR>1 && index($0, "id:") == 1 {
      sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); sub(/[[:space:]]+$/, ""); print; exit }' <<< "$content")"
    [[ "$declared" == "${BASH_REMATCH[1]}" ]] || MISMATCH+="  $f declares 'id: $declared'"$'\n'
  fi

  status="$(awk 'NR>1 && /^---$/ {exit} NR>1 && index($0, "status:") == 1 {
    sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); sub(/[[:space:]]+$/, ""); print; exit }' <<< "$content")"
  if [[ "$status" == "in-dev" || "$status" == "in-review" ]]; then
    assignee="$(awk 'NR>1 && /^---$/ {exit} NR>1 && index($0, "assignee:") == 1 {
      sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); sub(/[[:space:]]+$/, ""); print; exit }' <<< "$content")"
    [[ -z "$assignee" || "$assignee" == "null" ]] && UNASSIGNED+="  $f (status: $status)"$'\n'
  fi
done <<EOF
$ALL
EOF
if [[ -n "$MISMATCH" ]]; then
  problems=1
  echo "✗ files whose id: disagrees with their filename:" >&2
  printf '%s' "$MISMATCH" >&2
fi
if [[ -n "$UNASSIGNED" ]]; then
  problems=1
  echo "✗ claimed tasks with no assignee:" >&2
  printf '%s' "$UNASSIGNED" >&2
fi

n="$(printf '%s\n' "$ALL" | grep -c . || true)"
if ((problems)); then
  echo >&2
  ((unchecked > 0)) &&
    echo "  ! $unchecked file(s) could not be content-checked from this checkout" >&2
  echo "✗ roadmap audit failed over $n task file(s)" >&2
  exit 1
fi
note=""
((TRACKED_ONLY)) && note=" — narrowed: did not scan for untracked NEW-*.md files (tracked-only mode)"

if ((unchecked > 0)); then
  echo "✓ roadmap audit clean — $n task file(s); $unchecked could not be content-checked from this checkout$note"
else
  echo "✓ roadmap audit clean — $n task file(s), every id claimed exactly once$note"
fi
