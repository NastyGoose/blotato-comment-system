#!/usr/bin/env bash
#
# roadmap-claims.sh — list every task currently claimed (status: in-dev or in-review), with
# who holds it. Read-only: no lock, no push, nothing written. Reads the local checkout only —
# same convention as roadmap/README.md's "Finding what's open" grep recipe; a stale checkout
# gives a stale answer, `git pull` first if that matters.
#
#   roadmap-claims.sh
set -euo pipefail

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASKS_DIR="$PRIMARY/roadmap/tasks"

[[ $# -eq 0 ]] || { echo "usage: roadmap-claims.sh" >&2; exit 1; }
[[ -d "$TASKS_DIR" ]] || { echo "✗ no task directory at $TASKS_DIR" >&2; exit 1; }
shopt -s nullglob
task_files=("$TASKS_DIR"/*.md)
shopt -u nullglob
if ((${#task_files[@]} == 0)); then
  echo "· nothing currently claimed (no in-dev / in-review tasks)"
  exit 0
fi

rows="$(awk '
  FNR == 1 { fm = 0; id = ""; status = ""; assignee = ""; updated = ""; title = "" }
  /^---[[:space:]]*$/ {
    fm++
    if (fm == 2 && (status == "in-dev" || status == "in-review")) {
      a = assignee
      if (a == "" || a == "null") a = "(unassigned)"
      print status "|" updated "|" id "|" a "|" title
    }
    next
  }
  fm == 1 {
    line = $0
    if (line ~ /^id:/)       { v = line; sub(/^id:[[:space:]]*/, "", v);       sub(/[[:space:]]*#.*$/, "", v); id = v }
    if (line ~ /^status:/)   { v = line; sub(/^status:[[:space:]]*/, "", v);   sub(/[[:space:]]*#.*$/, "", v); status = v }
    if (line ~ /^assignee:/) { v = line; sub(/^assignee:[[:space:]]*/, "", v); sub(/[[:space:]]*#.*$/, "", v); assignee = v }
    if (line ~ /^updated:/)  { v = line; sub(/^updated:[[:space:]]*/, "", v);  sub(/[[:space:]]*#.*$/, "", v); updated = v }
    if (line ~ /^title:/)    { v = line; sub(/^title:[[:space:]]*/, "", v);    sub(/[[:space:]]*#.*$/, "", v); title = v }
  }
' "${task_files[@]}" | sort -t'|' -k1,1 -k2,2)"

if [[ -z "$rows" ]]; then
  echo "· nothing currently claimed (no in-dev / in-review tasks)"
  exit 0
fi

printf '%-8s %-10s %-20s %-10s %s\n' "ID" "STATUS" "ASSIGNEE" "UPDATED" "TITLE"
while IFS='|' read -r status updated id assignee title; do
  printf '%-8s %-10s %-20s %-10s %s\n' "$id" "$status" "$assignee" "$updated" "$title"
done <<<"$rows"
