#!/usr/bin/env bash
#
# adr-audit.sh — read-only check on docs/decisions/: it never edits ADR files, the index, or
# reservation tags. --fetch is not read-only in the git-plumbing sense — it writes and prunes this
# checkout's own remote-tracking refs (see the --prune comment below).
#
#   adr-audit.sh                                   # audit this checkout's files and index
#   adr-audit.sh --fetch                           # also fetch every remote branch and widen the
#                                                  # file/duplicate scan
#   adr-audit.sh --fetch --max-reservation-age N   # override the abandoned-reservation age floor
#                                                  # (seconds; default 86400 — see below)
#
# Reports, and exits 1 on, any of:
#   · a number claimed by more than one file in this checkout
#   · under --fetch, a number claimed by different FILES (different slugs) on different refs —
#     the same file PATH appearing on several refs stays quiet, since that's just an open PR
#     legitimately editing its own ADR body; path, not blob content, is the discriminator, because
#     an in-flight edit changes the blob without changing which ADR it is
#   · an index row with no matching file, or a file with no index row
#   · a `# ADR NNNN` heading disagreeing with its own filename
#   · a filename outside the NNNN-<slug>.md grammar
#   · a reservation tag (refs/tags/adr-NNNN) with no file anywhere, whose annotated tag object is
#     older than the age floor (default 24h) — an abandoned reservation, repaired with
#     `.claude/bin/adr-alloc.sh --release NNNN`. A younger reservation with no file yet is reported
#     as a note, not a failure: that's the ordinary shape of another session's --create still
#     in flight.
#
# The same-checkout duplicate-number and orphan-file checks span origin/main under --fetch; heading
# and grammar checks only see files that exist in this checkout — counted but not content-checked
# otherwise, same honesty roadmap-audit.sh keeps about files it can't read locally. The cross-ref
# duplicate-number check and the abandoned-reservation check both widen further still, to EVERY
# remote branch, not just origin/main: a live, unmerged reservation's file — or a second ADR
# claiming an already-taken number — can sit on an unreviewed PR branch that origin/main hasn't
# seen yet, and judging either check only against origin/main would miss it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

DECISIONS_DIR="docs/decisions"
README="docs/decisions/README.md"

die() {
  echo "✗ $*" >&2
  exit 1
}

FETCH=0
MAX_AGE=86400
while (($#)); do
  case "$1" in
    --fetch) FETCH=1 ;;
    --max-reservation-age)
      shift
      [[ "${1:-}" =~ ^[0-9]+$ ]] || {
        echo "usage: adr-audit.sh [--fetch] [--max-reservation-age <seconds>]" >&2
        exit 1
      }
      # Base 10 explicitly: a zero-padded number under $(( )) parses as octal and dies on any digit
      # that isn't valid octal (e.g. 03600) — the exact trap adr-alloc.sh's next_free_adr documents.
      MAX_AGE=$((10#$1))
      ;;
    *)
      echo "usage: adr-audit.sh [--fetch] [--max-reservation-age <seconds>]" >&2
      exit 1
      ;;
  esac
  shift
done

if ((FETCH)); then
  # --prune: a remote-tracking ref for a branch already deleted on the origin would otherwise
  # linger here as a phantom claim — a false collision for the cross-ref duplicate check below.
  git fetch --quiet --prune origin '+refs/heads/*:refs/remotes/origin/*' || die "fetch failed — check the network and retry"
  # The leading `+` forces the update: a tag ref never fast-forwards, so once a number is released
  # and re-reserved, an unforced fetch is rejected and this checkout keeps a stale local tag object
  # whose tagger date belongs to the dead reservation, not the live one.
  git fetch --quiet origin '+refs/tags/adr-*:refs/tags/adr-*' 2>/dev/null || true
fi

# This checkout's own docs/decisions/NNNN-*.md paths, skipping README.md and adr-template.md.
local_decision_files() {
  local f base
  for f in "$DECISIONS_DIR"/*; do
    [[ -e "$f" ]] || continue
    base="${f##*/}"
    [[ "$base" == "README.md" || "$base" == "adr-template.md" ]] && continue
    printf '%s\n' "$f"
  done
}

paths() {
  {
    if ((FETCH)); then
      git ls-tree -r --name-only origin/main -- "$DECISIONS_DIR" 2>/dev/null |
        grep -vxF "$DECISIONS_DIR/README.md" | grep -vxF "$DECISIONS_DIR/adr-template.md" || true
    fi
    local_decision_files
  } | sort -u
}

# One `<ref><TAB><path>` line per ADR file across every remote branch — the tab assumes neither
# field ever contains one. A ref carrying no ADR-numbered files (an orphan or pre-ADR branch) is
# normal, not an error, so the per-ref grep finding nothing must not abort the walk.
all_remote_decision_paths() {
  local ref path
  git for-each-ref --format='%(refname)' refs/remotes/origin 2>/dev/null | grep -vxF refs/remotes/origin/HEAD |
    while IFS= read -r ref; do
      git ls-tree -r --name-only "$ref" -- "$DECISIONS_DIR" 2>/dev/null |
        { grep -E "^${DECISIONS_DIR}/[0-9][0-9][0-9][0-9]-.*\.md$" || true; } | while IFS= read -r path; do
        printf '%s\t%s\n' "$ref" "$path"
      done
    done
}

# Bare four-digit numbers, one per line — which file claims a number doesn't matter here, only
# whether it's claimed at all.
all_remote_decision_numbers() {
  all_remote_decision_paths | awk -F'\t' '{print $2}' |
    sed -n "s|^${DECISIONS_DIR}/\\([0-9][0-9][0-9][0-9]\\)-.*\\.md\$|\\1|p"
}

human_age() {
  local s="$1"
  if ((s < 60)); then
    echo "${s}s"
  elif ((s < 3600)); then
    echo "$((s / 60))m"
  elif ((s < 86400)); then
    echo "$((s / 3600))h"
  else
    echo "$((s / 86400))d"
  fi
}

# Age of a reservation tag, in seconds — printed only when the local tag object is trustworthy:
# an annotated tag (not lightweight), with a tagger date, whose sha matches what `ls-remote` just
# reported for the same ref. Any mismatch means the local object is stale or was never fetched
# (network trouble, or the `+refs/tags/...` above still lost a race) — the undated class, never a
# guess. A negative result (clock skew between machines) clamps to 0 rather than going abandoned.
reservation_age_seconds() {
  local id="$1" remote_sha="$2"
  local type sha tagged
  read -r type sha tagged < <(
    git for-each-ref --format='%(objecttype) %(objectname) %(taggerdate:unix)' "refs/tags/adr-$id"
  ) || return 0
  [[ "$type" == "tag" && "$sha" == "$remote_sha" && -n "$tagged" ]] || return 0
  local age=$(($(date +%s) - tagged))
  ((age < 0)) && age=0
  echo "$age"
}

ALL="$(paths)"
[[ -n "$ALL" ]] || { echo "✗ no ADR files under $DECISIONS_DIR/" >&2; exit 1; }

problems=0

DUPES="$(printf '%s\n' "$ALL" |
  sed -n 's|^docs/decisions/\([0-9][0-9][0-9][0-9]\)-.*\.md$|\1|p' |
  sort | uniq -d)"
if [[ -n "$DUPES" ]]; then
  problems=1
  echo "✗ numbers claimed by more than one file:" >&2
  for id in $DUPES; do
    echo "  $id" >&2
    printf '%s\n' "$ALL" | grep -E "^${DECISIONS_DIR}/${id}-[^/]*\.md$" | sed 's/^/    /' >&2
  done
  echo "  repair one side with: .claude/bin/adr-alloc.sh --rekey --file <path>" >&2
fi

# Under --fetch only (the per-branch walk is the cost this flag exists to gate): a number can look
# clean from every single ref's own vantage point and still be double-claimed once refs are
# compared against each other — the cross-ref double-claim this check exists to catch. The key is
# the file PATH, not its blob: an open PR legitimately keeps editing its own ADR body, so the same
# ADR carries different blobs on different refs, and content would misreport that as a collision.
if ((FETCH)); then
  CLAIMS="$(
    {
      all_remote_decision_paths | sed -E 's|^refs/remotes/origin/||'
      local_decision_files | awk '{print "(this checkout)\t" $0}'
    } | sort -u
  )"
  CROSS_NUMS="$(printf '%s\n' "$CLAIMS" | awk -F'\t' '{print $2}' |
    sed -n "s|^${DECISIONS_DIR}/\\([0-9][0-9][0-9][0-9]\\)-.*\\.md\$|\\1|p" | sort -u)"
  CROSS_REPORT=""
  for id in $CROSS_NUMS; do
    # Already named by the same-checkout DUPES check above — do not report the same number twice.
    printf '%s\n' "$DUPES" | grep -qxF "$id" && continue
    DISTINCT_PATHS="$(printf '%s\n' "$CLAIMS" | awk -F'\t' -v id="$id" -v dir="$DECISIONS_DIR" \
      '$2 ~ ("^" dir "/" id "-[^/]*\\.md$") {print $2}' | sort -u)"
    n_paths="$(printf '%s\n' "$DISTINCT_PATHS" | grep -c . || true)"
    ((n_paths >= 2)) || continue
    problems=1
    CROSS_REPORT="${CROSS_REPORT}  $id"$'\n'
    while IFS= read -r p; do
      refs_for_path="$(printf '%s\n' "$CLAIMS" | awk -F'\t' -v p="$p" '$2==p {print $1}' | sort -u |
        tr '\n' ',' | sed -E 's/,$//; s/,/, /g')"
      CROSS_REPORT="${CROSS_REPORT}    $p ($refs_for_path)"$'\n'
    done <<<"$DISTINCT_PATHS"
  done
  if [[ -n "$CROSS_REPORT" ]]; then
    echo "✗ a number claimed by different files on different refs:" >&2
    printf '%s' "$CROSS_REPORT" >&2
    echo "  repair one side with: .claude/bin/adr-alloc.sh --rekey --file <path>" >&2
  fi
fi

MISNAMED="$(printf '%s\n' "$ALL" | grep -vE "^${DECISIONS_DIR}/[0-9][0-9][0-9][0-9]-[a-z0-9]+(-[a-z0-9]+)*\.md\$" || true)"
if [[ -n "$MISNAMED" ]]; then
  problems=1
  echo "✗ filenames outside the NNNN-<slug>.md grammar:" >&2
  printf '%s\n' "$MISNAMED" | sed 's/^/  /' >&2
fi

MISMATCH=""
unchecked=0
while IFS= read -r f; do
  [[ -f "$f" ]] || { unchecked=$((unchecked + 1)); continue; }
  base="${f##*/}"
  [[ "$base" =~ ^([0-9][0-9][0-9][0-9])- ]] || continue
  heading="$(head -1 "$f")"
  declared="${heading#\# ADR }"
  declared="${declared%% *}"
  [[ "$declared" == "${BASH_REMATCH[1]}" ]] || MISMATCH+="  $f heading declares 'ADR $declared'"$'\n'
done <<EOF
$ALL
EOF
if [[ -n "$MISMATCH" ]]; then
  problems=1
  echo "✗ files whose heading disagrees with their filename:" >&2
  printf '%s' "$MISMATCH" >&2
fi

# Under --fetch, union origin/main's index with this checkout's own — the same union paths()
# takes over files, for the same reason: a freshly allocated, still-unmerged ADR (the one a task
# branch is adding right now is the standing example) has an index row here that origin/main
# doesn't have yet, and reading origin/main's index alone would call that row's own file an orphan.
if ((FETCH)); then
  README_TEXT="$(
    { git show origin/main:"$README" 2>/dev/null; cat "$README" 2>/dev/null; }
  )"
else
  README_TEXT="$(cat "$README")"
fi
INDEXED="$(printf '%s\n' "$README_TEXT" | grep -oE '^\| \[[0-9][0-9][0-9][0-9]\]' | grep -oE '[0-9][0-9][0-9][0-9]' | sort -u || true)"
FILED="$(printf '%s\n' "$ALL" | sed -n 's|^docs/decisions/\([0-9][0-9][0-9][0-9]\)-.*\.md$|\1|p' | sort -u)"
ORPHAN_ROWS="$(comm -23 <(printf '%s\n' "$INDEXED") <(printf '%s\n' "$FILED"))"
ORPHAN_FILES="$(comm -13 <(printf '%s\n' "$INDEXED") <(printf '%s\n' "$FILED"))"
if [[ -n "$ORPHAN_ROWS" ]]; then
  problems=1
  echo "✗ index rows with no matching file:" >&2
  printf '%s\n' "$ORPHAN_ROWS" | sed 's/^/  /' >&2
fi
if [[ -n "$ORPHAN_FILES" ]]; then
  problems=1
  echo "✗ files with no index row:" >&2
  printf '%s\n' "$ORPHAN_FILES" | sed 's/^/  /' >&2
fi

if ((FETCH)); then
  # Excludes the `^{}`-suffixed peeled lines ls-remote emits for annotated tags: those name the
  # commit the tag points AT, not the tag object itself, and it's the tag object's sha that
  # reservation_age_seconds compares against the local tag ref below.
  RESERVED_LS="$(git ls-remote --tags origin 'refs/tags/adr-*' 2>/dev/null | grep -v '\^{}$' || true)"
  RESERVED="$(printf '%s\n' "$RESERVED_LS" |
    sed -n 's|.*refs/tags/adr-\([0-9][0-9][0-9][0-9]\)$|\1|p' | sort -u || true)"
  # Judged against every remote branch, not just origin/main plus this checkout (FILED alone):
  # a live, unmerged reservation's file sits on an unreviewed PR branch and would otherwise be
  # indistinguishable from an abandoned one — releasing one on that evidence is the shape of
  # double-claim this tool exists to close.
  CLAIMED_ANYWHERE="$(printf '%s\n%s\n' "$FILED" "$(all_remote_decision_numbers)" | sort -u)"
  UNCLAIMED="$(comm -23 <(printf '%s\n' "$RESERVED") <(printf '%s\n' "$CLAIMED_ANYWHERE"))"

  ABANDONED="" INFLIGHT="" UNDATED=""
  if [[ -n "$UNCLAIMED" ]]; then
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      remote_sha="$(printf '%s\n' "$RESERVED_LS" | awk -v ref="refs/tags/adr-$id" '$2 == ref {print $1}')"
      age="$(reservation_age_seconds "$id" "$remote_sha")"
      if [[ -z "$age" ]]; then
        UNDATED="${UNDATED}  adr-$id"$'\n'
      elif ((age >= MAX_AGE)); then
        ABANDONED="${ABANDONED}  adr-$id (reserved $(human_age "$age") ago)"$'\n'
      else
        INFLIGHT="${INFLIGHT}  adr-$id (reserved $(human_age "$age") ago)"$'\n'
      fi
    done <<<"$UNCLAIMED"
  fi

  if [[ -n "$ABANDONED" ]]; then
    problems=1
    echo "✗ reservation tags with no file anywhere, older than $(human_age "$MAX_AGE") (abandoned reservations):" >&2
    printf '%s' "$ABANDONED" >&2
    echo "  release with: .claude/bin/adr-alloc.sh --release <NNNN>" >&2
  fi
  if [[ -n "$INFLIGHT" ]]; then
    echo "! reservation tag(s) with no file yet, younger than $(human_age "$MAX_AGE") — another session's --create in flight looks exactly like this; not reported as abandoned:" >&2
    printf '%s' "$INFLIGHT" >&2
  fi
  if [[ -n "$UNDATED" ]]; then
    echo "! reservation tag(s) whose age could not be read (tag object not fetched, not annotated, or the local tag no longer matches what the remote just reported — released and re-reserved mid-run) — not reported as abandoned; re-run --fetch, and if the mismatch persists the number was re-reserved by someone else:" >&2
    printf '%s' "$UNDATED" >&2
  fi
fi

n="$(printf '%s\n' "$ALL" | grep -c . || true)"
if ((problems)); then
  echo >&2
  ((unchecked > 0)) &&
    echo "  ! $unchecked file(s) exist only on origin/main and could not be content-checked from this checkout" >&2
  echo "✗ ADR audit failed over $n file(s)" >&2
  exit 1
fi
if ((unchecked > 0)); then
  echo "✓ ADR audit clean — $n file(s); $unchecked exist only on origin/main and could not be content-checked from this checkout"
else
  echo "✓ ADR audit clean — $n file(s), every number claimed exactly once"
fi
