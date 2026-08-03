#!/usr/bin/env bash
#
# adr-alloc.sh — allocate, rekey, or release an ADR number without a scan-then-write race.
#
#   adr-alloc.sh --create <slug> [--title "<title>"] [--dry-run]
#   adr-alloc.sh --rekey --file <path> [--dry-run]
#   adr-alloc.sh --release <NNNN> [--dry-run]
#
# ADRs land through a PR, not a metadata push straight to main (unlike roadmap-status.sh's task
# ids), so there is no "the push is the lock" primitive to piggyback on here. Instead, taking a
# number means pushing a fresh, per-attempt annotated tag object to `refs/tags/adr-NNNN`: a tag
# ref never fast-forwards, so a second push of the same tag name is rejected with "already
# exists" even when the incoming commit is a descendant of the existing one — a true remote
# compare-and-swap. See the ADR that records this allocator's design for the full rationale,
# including why a *lightweight* tag pinned to a sha is not enough — it can silently no-op
# ("Everything up-to-date") instead of rejecting. The tag's message also stamps
# `branch=<branch>`, captured from the checkout running this script (see allocate_reservation) —
# adr-provenance.sh reads that field back at pre-push to attribute the reservation to the branch
# that actually earned it (see the relevant ADR). This push, and --release's matching delete, go
# out with --no-verify: the tag is a content-free CAS against an existing origin/main sha, so
# there's no change for a content gate to check, and gating it on the working tree's own lint
# state would let an unrelated failure abort a real rekey. The branch's own code push still pays
# every hook.
#
# --create copies adr-template.md to docs/decisions/NNNN-<slug>.md, stamps the heading/status/
# date, and inserts the index row — all left UNCOMMITTED; the branch's own commit picks it up at
# FINISH. The number is an output, never an input.
#
# --rekey moves an existing ADR to a freshly reserved number (fixing a hand-repaired collision).
# The index row is found by the file's own link target, never by number — a duplicate-number
# index (the state this exists to repair) can have two rows sharing one NNNN, and keying on the
# number instead of the file is what corrupted the index before. The index itself is mutated by
# exactly one validated rename, so the row moves or nothing changes. Inbound references are
# rewritten by the SAME principle: a link target (or an [ADR NNNN] label immediately in front of
# one) names the rekeyed file exactly, so it is rewritten even when another file still claims the
# old number — attribution comes from what the link points at, never from the shared number. A
# bare "ADR NNNN" mention with no link attributing it stays genuinely ambiguous only when another
# file still claims the number, and is reported instead of guessed at; with a single claimant,
# every form — link and bare — is unambiguous and gets rewritten. roadmap/** is never edited by
# either path (the single-writer rule: a clone's roadmap copy is stale by definition, and roadmap
# files are only ever written in the primary checkout) — its mentions are reported for hand repair.
#
# --release deletes an abandoned reservation tag. Refuses if any file — on origin/main or on ANY
# other remote branch — already claims the number: a live, unmerged reservation's file sits on an
# unmerged PR branch, and would otherwise look identical to an abandoned one. This still cannot
# see a purely local, unpushed branch; that residual gap is irreducible for a script that only
# talks to the remote, and is not "safe by construction" the way a landed origin/main file is.
#
# Runs in a task clone, not the primary checkout: no port-registry check, no main-branch check.
# Must also run ON the task branch itself, not merely in the task clone: adr-provenance.sh (see
# its own header) attributes a reservation to whatever branch was checked out when it was
# allocated, so allocating from any other branch — including main, even inside the right clone —
# makes the number read as foreign the moment the task branch tries to push it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

TODAY="$(date +%F)"
TEMPLATE="docs/decisions/adr-template.md"
DECISIONS_DIR="docs/decisions"
README="docs/decisions/README.md"

DRY_RUN=0
MODE=""
SLUG=""
TITLE=""
FILE_ARG=""
RELEASE_ID=""

die() {
  echo "✗ $*" >&2
  exit 1
}

# Every .tmp writer that touches the index or an ADR body asks adr_tmp for its path instead of
# writing "$file.tmp" directly, so on_exit's cleanup below can find and remove it on every exit
# path — die, a real crash, ^C — not just the happy path's own mv. A sibling of $1 (not a
# mktemp -d elsewhere), so the eventual `mv` back over $1 stays a same-filesystem rename.
# witness_exit's own temp, and rekey_mode's roadmap-mentions collector, are the two exceptions —
# see their own comments for why; both still register into TMP_FILES so cleanup_tmps sweeps them.
TMP_FILES=()
ADR_TMP=""

# Sets ADR_TMP rather than echoing it: echoing would require a caller to capture it with a
# command substitution, and command substitution forks a subshell — the TMP_FILES+=() below would
# mutate the subshell's copy of the array and vanish with it, leaving the registry permanently
# empty and cleanup_tmps a no-op.
adr_tmp() {
  ADR_TMP="$1.tmp.$$"
  TMP_FILES+=("$ADR_TMP")
}

cleanup_tmps() {
  local f
  # bash 3.2 (macOS) errors on "${arr[@]}" for an empty array under set -u.
  for f in "${TMP_FILES[@]+"${TMP_FILES[@]}"}"; do
    rm -f "$f"
  done
}

mkdir -p "$ROOT/.claude/local"
LOCK_FILE="$ROOT/.claude/local/adr-alloc.lock"
LOCK_HELD=0

# Mutual-exclusion witness for adr-selftest.sh only — see roadmap-status.sh's witness_enter for
# the full rationale. ADR_LOCK_WITNESS is this script's name for the same hook.
LOCK_WITNESS="${ADR_LOCK_WITNESS:-}"

witness_enter() {
  [[ -n "$LOCK_WITNESS" ]] || return 0
  if [[ -s "$LOCK_WITNESS" ]]; then
    printf 'pid %s acquired while already held by: %s\n' "$$" "$(tr '\n' ' ' <"$LOCK_WITNESS")" \
      >>"$LOCK_WITNESS.violations"
  fi
  printf '%s\n' "$$" >>"$LOCK_WITNESS"
}

witness_exit() {
  [[ -n "$LOCK_WITNESS" ]] || return 0
  if (($(wc -l <"$LOCK_WITNESS" 2>/dev/null || echo 0) > 1)); then
    printf 'pid %s released while others still held: %s\n' "$$" "$(tr '\n' ' ' <"$LOCK_WITNESS")" \
      >>"$LOCK_WITNESS.violations"
  fi
  # grep -v exits 1 (not just non-matching) when every line is filtered out, the common case here
  # (this process was the only holder), so the two steps below run unconditionally.
  # Deliberately not routed through adr_tmp: this runs inside on_exit, after cleanup_tmps has
  # already fired for this same exit, so registering a new temp here would never get swept — both
  # writes are already best-effort (their own `2>/dev/null || true`) against a selftest-only
  # witness file, never the index or an ADR body.
  grep -vxF "$$" "$LOCK_WITNESS" >"$LOCK_WITNESS.tmp.$$" 2>/dev/null || true
  mv "$LOCK_WITNESS.tmp.$$" "$LOCK_WITNESS" 2>/dev/null || true
}

release_lock() {
  ((LOCK_HELD)) || return 0
  LOCK_HELD=0
  # Never remove a lock we no longer own: a waiter may have reclaimed it as stale.
  if [[ "$(cat "$LOCK_FILE" 2>/dev/null || true)" == "$$" ]]; then
    witness_exit
    rm -f "$LOCK_FILE" || true
  fi
}

# Defined and installed here, above arg parsing, not per-acquisition inside acquire_lock: bash
# only defines a function when execution reaches its "function() { ... }" statement, so trapping
# on_exit before cleanup_tmps/release_lock/witness_exit exist would fail with "command not found"
# on the very exit paths (--help, an early die, the shlock check) this is meant to cover.
# release_lock's own ((LOCK_HELD)) guard makes installing the trap this early safe.
on_exit() {
  cleanup_tmps
  release_lock
}
trap on_exit EXIT

while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --create)
      [[ -z "$MODE" ]] || die "--create, --rekey and --release are different jobs; run one at a time"
      MODE="create"
      [[ $# -ge 2 ]] || die "--create needs a slug"
      SLUG="$2"
      shift
      ;;
    --title)
      [[ $# -ge 2 ]] || die "--title needs a value"
      TITLE="$2"
      shift
      ;;
    --rekey)
      [[ -z "$MODE" ]] || die "--create, --rekey and --release are different jobs; run one at a time"
      MODE="rekey"
      ;;
    --file)
      [[ $# -ge 2 ]] || die "--file needs a path"
      FILE_ARG="$2"
      shift
      ;;
    --release)
      [[ -z "$MODE" ]] || die "--create, --rekey and --release are different jobs; run one at a time"
      MODE="release"
      [[ $# -ge 2 ]] || die "--release needs a number like 0031"
      RELEASE_ID="$2"
      shift
      ;;
    -h | --help)
      sed -n '2,41p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "unknown flag: $1" ;;
    *) die "unexpected argument: $1" ;;
  esac
  shift
done

[[ -n "$MODE" ]] || die "one of --create, --rekey or --release is required"

command -v shlock >/dev/null 2>&1 ||
  die "shlock not found — this script's allocation lock requires macOS's /usr/bin/shlock; there is no shell fallback"

# Optimistic concurrency without jitter is a thundering herd: every loser wakes, re-fetches and
# re-pushes in lockstep, and collides again. The attempt multiplier is clamped at 3 for the same
# reason roadmap-status.sh clamps it — growth beyond a few collisions only penalizes whoever is
# already losing. Copied verbatim from roadmap-status.sh's backoff().
backoff() {
  local attempt=$1
  ((attempt > 3)) && attempt=3
  local ms=$(((RANDOM % (100 * attempt)) + 25))
  sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
}

acquire_lock() {
  local deadline=$((SECONDS + 180)) owner
  until shlock -f "$LOCK_FILE" -p $$ 2>/dev/null; do
    owner="$(cat "$LOCK_FILE" 2>/dev/null || true)"
    ((SECONDS < deadline)) ||
      die "another session (pid ${owner:-unknown}) has held $LOCK_FILE for over 180s; if that process is gone, remove the file"
    backoff 3
  done
  LOCK_HELD=1
  witness_enter
}

# Fetches every remote branch head (not just main) into refs/remotes/origin/*. An ADR reservation
# is only as safe as the "is this number in use?" scan behind it, and a healthy in-flight
# reservation's file lives on an unmerged PR branch — origin/main alone cannot see it.
fetch_all_remote_branches() {
  git fetch --quiet origin '+refs/heads/*:refs/remotes/origin/*'
}

# Every docs/decisions/*.md path on every remote branch, as "refs/remotes/origin/<branch>:<path>"
# — the venue a live, unmerged reservation's file actually lives in. Judging in-use-ness from
# origin/main plus the local tree alone (the tool bug that invites a double-claim) makes every
# healthy in-flight PR indistinguishable from an abandoned reservation.
remote_decision_files() {
  local ref
  git for-each-ref --format='%(refname)' refs/remotes/origin 2>/dev/null | grep -vxF refs/remotes/origin/HEAD |
    while IFS= read -r ref; do
      git ls-tree -r --name-only "$ref" -- "$DECISIONS_DIR" 2>/dev/null | sed "s|^|$ref:|" || true
    done
}

remote_decision_numbers() {
  remote_decision_files | sed -n 's|.*/\([0-9][0-9][0-9][0-9]\)-[^/:]*\.md$|\1|p'
}

# Highest ADR number seen across three sources: every remote branch's tree (not just origin/
# main — see remote_decision_files), this working tree's untracked/uncommitted files, and every
# reservation tag on the remote (a number nobody has landed yet but somebody is mid-allocating).
# Any one of these being stale is exactly the race this tool exists to close, so all three are
# read fresh by the caller right before this runs. Each git call is guarded with `|| true`: under
# `set -euo pipefail`, a transient network failure inside this command substitution would
# otherwise abort the whole script with no ✗ diagnostic — this runs on every retry attempt.
next_free_adr() {
  local nums max f
  nums="$(
    {
      remote_decision_numbers || true
      for f in "$DECISIONS_DIR"/[0-9][0-9][0-9][0-9]-*.md; do
        [[ -e "$f" ]] || continue
        f="${f##*/}"
        printf '%s\n' "${f%%-*}"
      done
      git ls-remote --tags origin 'refs/tags/adr-*' 2>/dev/null |
        sed -n 's|.*refs/tags/adr-\([0-9][0-9][0-9][0-9]\)$|\1|p' || true
    } | sort -n
  )"
  max="$(printf '%s\n' "$nums" | tail -1)"
  # Base 10 explicitly: a zero-padded number under $(( )) parses as octal and dies on any digit
  # that isn't valid octal (e.g. 0029) — the exact trap roadmap-status.sh's next_free_id documents.
  printf '%04d' "$((10#${max:-0} + 1))"
}

# Fetches fresh state, then loops deriving the next free number and pushing its reservation tag
# CAS-style: a rejection whose text says the tag already exists means that number is genuinely
# taken (re-derive and retry); any other failure is a real transport problem and must not be
# retried silently. Prints the winning id on success.
allocate_reservation() {
  local attempt id sha out tmp_tag branch
  # A ref pointed straight at origin/main's sha would be byte-identical for every racer landing
  # on the same candidate number, and git treats re-pushing a ref's already-correct value as a
  # silent no-op, not a rejection — see this script's header for why it pushes a fresh annotated
  # tag object per attempt instead.
  tmp_tag="_adr-alloc-reserve-$$"
  # adr-provenance.sh reads this tag's branch= field back to attribute the reservation, so it must
  # be captured from the checkout that will actually carry the ADR file — a reservation allocated
  # from any other checkout reads as someone else's there. See this script's own header: it must
  # run in the task clone, on the task branch.
  branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"
  git tag -d "$tmp_tag" >/dev/null 2>&1 || true
  fetch_all_remote_branches ||
    die "fetch failed — nothing was reserved; retry once the network is back"
  git fetch --quiet origin 'refs/tags/adr-*:refs/tags/adr-*' 2>/dev/null || true
  sha="$(git rev-parse origin/main)"
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    id="$(next_free_adr)"
    git tag -f -a -m "adr-alloc reservation branch=$branch pid=$$ attempt=$attempt $(date +%s.%N 2>/dev/null || date +%s)" \
      "$tmp_tag" "$sha" >/dev/null
    # --no-verify: see the header — this tag is a content-free CAS, not a code push.
    if out="$(git push --no-verify origin "refs/tags/${tmp_tag}:refs/tags/adr-$id" 2>&1)"; then
      git tag -d "$tmp_tag" >/dev/null 2>&1 || true
      echo "$id"
      return 0
    fi
    if [[ "$out" == *"already exists"* ]]; then
      echo "  ! adr-$id reservation already exists (attempt $attempt/16) — retrying" >&2
      backoff "$attempt"
      fetch_all_remote_branches || {
        git tag -d "$tmp_tag" >/dev/null 2>&1 || true
        die "fetch failed — retry once the network is back"
      }
      git fetch --quiet origin 'refs/tags/adr-*:refs/tags/adr-*' 2>/dev/null || true
      sha="$(git rev-parse origin/main)"
      continue
    fi
    git tag -d "$tmp_tag" >/dev/null 2>&1 || true
    die "reservation push failed for a reason other than the number being taken: $out"
  done
  git tag -d "$tmp_tag" >/dev/null 2>&1 || true
  die "adr-alloc kept losing the reservation race after 16 attempts — a throughput bound, not a collision; nothing was reserved, retry."
}

# Shared ordering logic for insert_index_row and replace_index_row: prints the separator, then
# inserts $row just before the first row whose [NNNN] exceeds $id, and falls back to the END block
# for the numeric end of the table. onetrueawk has no capture-group match(), hence the
# index()+substr() dance instead of a regex group. The END block's row branch is load-bearing:
# without it, a row destined for the numeric end of the table is only ever printed when a non-row
# line follows the table in the file — if the table is the last thing in README.md, awk would
# otherwise hit EOF with inserted==0 and drop the row silently even though the script still exits
# 0. The END block's saw_sep branch closes the same failure shape one level up: a README whose
# separator line never matches byte-exactly (missing entirely, or defeated by a CRLF `\r` before
# the `$` anchor) would, without it, fall every row through to the same EOF case and get the row
# appended outside the table while still exiting 0 — exit 3 turns that into a loud failure instead.
# shellcheck disable=SC2016 # this is an awk program, not a shell expression — no expansion wanted
readonly ADR_INDEX_ORDER_AWK='
/^\| --- \| --- \| --- \| --- \|$/ { print; sep = 1; saw_sep = 1; next }
sep && /^\| \[[0-9][0-9][0-9][0-9]\]/ {
  n = substr($0, index($0, "[") + 1, 4)
  if (!inserted && (n + 0) > (id + 0)) { print row; inserted = 1 }
  print
  next
}
sep {
  if (!inserted) { print row; inserted = 1 }
  sep = 0
  print
  next
}
{ print }
END {
  if (!saw_sep) exit 3
  if (!inserted) print row
}
'

# Inserts $2 (a full markdown table row) into the index table in docs/decisions/README.md, in
# numeric order by the row's own [NNNN] link — see ADR_INDEX_ORDER_AWK above for the ordering
# logic itself.
#
# $row goes to awk through ENVIRON, not -v: -v processes \t and \\ escapes and rejects a literal
# newline outright, so any unvalidated interpolation of file content into an awk value is a crash
# or a mangled row waiting to happen. The newline check below is the same property enforced a
# second way, so it holds even for a caller that never goes near ENVIRON.
insert_index_row() {
  local id="$1" row="$2" tmp rc=0
  [[ "$row" != *$'\n'* ]] || die "insert_index_row: row for ADR $id contains a newline"
  adr_tmp "$README"
  tmp="$ADR_TMP"
  ADR_ROW="$row" awk -v id="$id" \
    'BEGIN { row = ENVIRON["ADR_ROW"]; sep = 0; inserted = 0; saw_sep = 0 }
'"$ADR_INDEX_ORDER_AWK" \
    "$README" >"$tmp" || rc=$?
  if ((rc == 3)); then
    die "insert_index_row: $README has no '| --- | --- | --- | --- |' separator row — repair the index by hand"
  elif ((rc != 0)); then
    die "insert_index_row: awk failed while building the new index (exit $rc)"
  fi
  grep -qxF "$row" "$tmp" ||
    die "insert_index_row: the row for ADR $id was not written into $README — refusing to overwrite the index with a dropped row"
  mv "$tmp" "$README"
}

# Selects the index row whose link target is exactly $1 — a literal comparison of the extracted
# target, never a number regex, so a duplicate-number index (the state --rekey exists to repair)
# can't make this pick the wrong file's row. Both failure modes die before any mutation: no match
# and more than one match are equally unsafe to guess through.
find_index_row() {
  local base="$1" matches count
  matches="$(awk -v base="$base" '
    /^\| \[[0-9][0-9][0-9][0-9]\]\(/ {
      rest = substr($0, index($0, "](") + 2)
      if (substr(rest, 1, index(rest, ")") - 1) == base) print
    }
  ' "$README")"
  count="$(printf '%s\n' "$matches" | grep -c . || true)"
  case "$count" in
    0) die "no index row found for $base in $README" ;;
    1) printf '%s' "$matches" ;;
    *) die "more than one index row links to $base — repair the index by hand" ;;
  esac
}

# Rewrites only the leading [old_id](old_base) link of $1 to [new_id](new_base); title, status
# and date pass through untouched. The two asserts are what stop a malformed old link from
# silently producing a "new" row identical to the row it's meant to replace.
renumber_row() {
  local row="$1" old_id="$2" old_base="$3" new_id="$4" new_base="$5" newrow
  newrow="$(printf '%s' "$row" | perl -pe "s/\\[${old_id}\\]\\(\\Q${old_base}\\E\\)/[${new_id}](${new_base})/")"
  [[ "$newrow" != "$row" ]] || die "renumber_row: rewriting $old_base → $new_base did not change the row"
  [[ "$newrow" == *"[$new_id]($new_base)"* ]] || die "renumber_row: rewritten row does not contain [$new_id]($new_base)"
  printf '%s' "$newrow"
}

# One awk pass that both drops $1 (the old row) and inserts $3 (the new row, for ADR $2) at its
# numeric position — a single mutation of $README, so a run that dies partway through never
# leaves a row deleted without its replacement written back. Shares ADR_INDEX_ORDER_AWK's ordering
# logic with insert_index_row, above. $1/$3 go to awk through ENVIRON — see insert_index_row on
# why, not -v.
#
# Every validation failure below returns 1 instead of calling die: the caller (rekey_mode) already
# knows what's on disk at this point — reservation spent, file moved, heading rewritten — and can
# report that alongside whichever invariant this function found broken. A bare die() here would
# print only this function's own message and exit before the caller ever got a chance to add that
# context.
replace_index_row() {
  local old_row="$1" new_id="$2" new_row="$3" tmp new_count old_count before after rc=0
  if [[ "$new_row" == *$'\n'* ]]; then
    printf '✗ replace_index_row: new row for ADR %s contains a newline\n' "$new_id" >&2
    return 1
  fi
  if [[ "$old_row" == *$'\n'* ]]; then
    printf '✗ replace_index_row: old row contains a newline\n' >&2
    return 1
  fi
  adr_tmp "$README"
  tmp="$ADR_TMP"
  ADR_OLD_ROW="$old_row" ADR_NEW_ROW="$new_row" awk -v id="$new_id" \
    'BEGIN { old_row = ENVIRON["ADR_OLD_ROW"]; row = ENVIRON["ADR_NEW_ROW"]; sep = 0; inserted = 0; saw_sep = 0 }
    /^\| \[[0-9][0-9][0-9][0-9]\]/ && $0 == old_row { next }
'"$ADR_INDEX_ORDER_AWK" \
    "$README" >"$tmp" || rc=$?
  if ((rc == 3)); then
    printf '✗ replace_index_row: %s has no "| --- | --- | --- | --- |" separator row — repair the index by hand\n' \
      "$README" >&2
    return 1
  elif ((rc != 0)); then
    printf '✗ replace_index_row: awk failed while building the new index (exit %s)\n' "$rc" >&2
    return 1
  fi

  new_count="$(grep -cxF "$new_row" "$tmp" || true)"
  old_count="$(grep -cxF "$old_row" "$tmp" || true)"
  before="$(grep -cE '^\| \[[0-9][0-9][0-9][0-9]\]\(' "$README" || true)"
  after="$(grep -cE '^\| \[[0-9][0-9][0-9][0-9]\]\(' "$tmp" || true)"
  if [[ "$new_count" -ne 1 ]]; then
    printf '✗ replace_index_row: new row for ADR %s not written exactly once (found %s) — %s untouched\n' \
      "$new_id" "$new_count" "$README" >&2
    return 1
  fi
  if [[ "$old_count" -ne 0 ]]; then
    printf '✗ replace_index_row: old row still present after replace — %s untouched\n' "$README" >&2
    return 1
  fi
  if [[ "$after" -ne "$before" ]]; then
    printf '✗ replace_index_row: row count changed (%s → %s) — %s untouched\n' "$before" "$after" "$README" >&2
    return 1
  fi
  mv "$tmp" "$README"
}

# Copies adr-template.md into $1's shape: heading with the real id and title, Status pinned to
# Proposed (the template's own "Proposed | Accepted | Superseded by ADR NNNN" is a legend, not a
# value), and Date to today.
stamp_new_adr() {
  local file="$1" id="$2" title="$3" tmp
  adr_tmp "$file"
  tmp="$ADR_TMP"
  awk -v id="$id" -v title="$title" -v today="$TODAY" '
    NR == 1 { print "# ADR " id " — " title; next }
    /^- \*\*Status:\*\*/ { print "- **Status:** Proposed"; next }
    /^- \*\*Date:\*\*/ { print "- **Date:** " today; next }
    { print }
  ' "$file" >"$tmp" && mv "$tmp" "$file"
}

# Rewrites $1's `# ADR NNNN` heading to the new number, keeping the em-dash and title as-is.
rewrite_heading_number() {
  local file="$1" new="$2" tmp
  adr_tmp "$file"
  tmp="$ADR_TMP"
  awk -v new="$new" '
    NR == 1 && /^# ADR [0-9][0-9][0-9][0-9] /  {
      print "# ADR " new substr($0, 11)
      next
    }
    { print }
  ' "$file" >"$tmp" && mv "$tmp" "$file"
}

# Turns $1 (grep -n output: "line:content...") into "$2:line" pairs, one per matched line — the
# roadmap-skip branch and the trailing report both need the same shape, in rewrite_refs AND
# rewrite_refs_for_file, so this is the one place that does it. With $3 given, the pairs are
# appended to that file (the roadmap_out collector) instead of printed to stdout.
# emit_hits <before> <file> [dest]
emit_hits() {
  local before="$1" f="$2" dest="${3:-}"
  if [[ -n "$dest" ]]; then
    printf '%s\n' "$before" | while IFS=: read -r line _rest; do
      echo "$f:$line"
    done >>"$dest"
  else
    printf '%s\n' "$before" | while IFS=: read -r line _rest; do
      echo "$f:$line"
    done
  fi
}

# The four unambiguous inbound reference forms surveyed across the repo: "ADR NNNN", "ADR-NNNN",
# "](NNNN-slug.md)" and "](docs/decisions/NNNN-slug.md)". Matching on four literal digits, not a
# generic \d+, is what leaves adr-template.md's "Superseded by ADR NNNN" placeholder untouched —
# NNNN is not four digits. perl, not sed, because BSD sed on macOS has no \b word boundary.
#
# Used only on the single-claimant path, where the number alone is already unambiguous — see
# rewrite_refs_for_file for the shared-number path, which attributes by link target instead.
# $3 is a path this function appends "file:line" to for every match under roadmap/ instead of
# rewriting it (single-writer rule) — a plain return value would need capturing via $(...), which
# forks a subshell and drops anything this function assigned rather than printed.
rewrite_refs() {
  local old="$1" new="$2" roadmap_out="$3" f before
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    before="$(grep -nE "ADR[ -]${old}([^0-9]|\$)|\]\((docs/decisions/)?${old}-" "$f" 2>/dev/null || true)"
    [[ -n "$before" ]] || continue
    if [[ "$f" == ./roadmap/* ]]; then
      emit_hits "$before" "$f" "$roadmap_out"
      continue
    fi
    perl -pi -e "
      s/\\bADR-${old}\\b/ADR-${new}/g;
      s/\\bADR ${old}\\b/ADR ${new}/g;
      s/\\]\\(${old}-/](${new}-/g;
      s/\\]\\(docs\\/decisions\\/${old}-/](docs\\/decisions\\/${new}-/g;
    " "$f"
    emit_hits "$before" "$f"
  done < <(grep -rlE "ADR[ -]${old}([^0-9]|\$)|\]\((docs/decisions/)?${old}-" \
    --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=fixtures . 2>/dev/null || true)
}

# The shared-number counterpart to rewrite_refs: attributes by link TARGET, never by number, so a
# rewrite is safe even while another file still claims old_id. A link target naming old_base (with
# or without the docs/decisions/ prefix), and an [ADR NNNN] label immediately in front of one,
# names the file being rekeyed exactly and is rewritten; a link naming a different NNNN-*.md is
# the other claimant's and is never touched; a bare "ADR NNNN" mention with no link attributing it
# stays genuinely ambiguous and is left for scan_remaining_mentions to report. Label forms are
# substituted before their bare-target counterparts so a rewritten label's own target is not
# re-matched by the next substitution. \Q...\E guards the basename's literal dots and dashes from
# being read as regex metacharacters — same convention as renumber_row. The label substitutions
# capture the "ADR[ -]" separator into a group and replay it as ${1} rather than hardcoding a
# space, so "[ADR-NNNN]" stays hyphenated after the rewrite instead of drifting to "[ADR NNNN]" —
# rewrite_refs (the single-claimant path) already preserves it this way. ${1}, not \1: \1 followed
# immediately by the new id's leading digit parses as the octal escape \10 instead of a
# backreference plus a literal "0" — the braced form is the one that disambiguates the boundary.
# $5 collects roadmap/ skips — see rewrite_refs on why a return value can't be used for that
# instead.
rewrite_refs_for_file() {
  local old_id="$1" new_id="$2" old_base="$3" new_base="$4" roadmap_out="$5" f before
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    before="$(grep -nF -e "](${old_base})" -e "](docs/decisions/${old_base})" "$f" 2>/dev/null || true)"
    [[ -n "$before" ]] || continue
    if [[ "$f" == ./roadmap/* ]]; then
      emit_hits "$before" "$f" "$roadmap_out"
      continue
    fi
    perl -pi -e "
      s/\\[ADR([ -])${old_id}\\]\\(docs\\/decisions\\/\\Q${old_base}\\E\\)/[ADR\${1}${new_id}](docs\\/decisions\\/${new_base})/g;
      s/\\[ADR([ -])${old_id}\\]\\(\\Q${old_base}\\E\\)/[ADR\${1}${new_id}](${new_base})/g;
      s/\\]\\(docs\\/decisions\\/\\Q${old_base}\\E\\)/](docs\\/decisions\\/${new_base})/g;
      s/\\]\\(\\Q${old_base}\\E\\)/](${new_base})/g;
    " "$f"
    emit_hits "$before" "$f"
  done < <(grep -rlF -e "](${old_base})" -e "](docs/decisions/${old_base})" \
    --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=fixtures . 2>/dev/null || true)
}

# Whatever still names $1 after rewrite_refs — real prose mentions like "took 0029" that are none
# of the four unambiguous forms, so rewriting them automatically risked rewriting an unrelated
# number that merely looks the same. Reported for a human to check by hand instead.
scan_remaining_mentions() {
  local old="$1"
  grep -rnE "(^|[^0-9])${old}([^0-9]|\$)" \
    --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=fixtures . 2>/dev/null || true
}

create_mode() {
  [[ "$SLUG" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] ||
    die "slug '$SLUG' must match ^[a-z0-9]+(-[a-z0-9]+)*\$"
  local title="$TITLE"
  if [[ -z "$title" ]]; then
    title="$(printf '%s' "$SLUG" | perl -pe 's/(^|-)([a-z])/\1\u\2/g; s/-/ /g')"
  fi
  [[ "$title" != *"|"* ]] || die "--title must not contain '|' — it would corrupt the README index table"

  if ((DRY_RUN)); then
    fetch_all_remote_branches || die "fetch failed — nothing was reserved; retry once the network is back"
    local id
    id="$(next_free_adr)"
    echo "  would reserve refs/tags/adr-$id, create $DECISIONS_DIR/${id}-${SLUG}.md, and insert its index row"
    exit 0
  fi

  acquire_lock
  local id target row existing
  id="$(allocate_reservation)"
  target="$DECISIONS_DIR/${id}-${SLUG}.md"
  existing=("$DECISIONS_DIR/${id}"-*.md)
  [[ -e "${existing[0]}" ]] &&
    die "$DECISIONS_DIR/${id}-* already exists (${existing[*]}) but adr-$id reserved as free — run .claude/bin/adr-audit.sh"

  cp "$TEMPLATE" "$target"
  stamp_new_adr "$target" "$id" "$title"
  row="| [$id](${id}-${SLUG}.md) | $title | Proposed | $TODAY |"
  insert_index_row "$id" "$row"

  echo "→ allocated ADR $id"
  echo "  $target"
}

rekey_mode() {
  [[ -n "$FILE_ARG" ]] || die "--rekey needs --file <path>"
  local src="$FILE_ARG" base old_id slug
  [[ -f "$src" ]] || die "$src does not exist"
  base="${src##*/}"
  [[ "$src" == "$DECISIONS_DIR/$base" ]] || die "$src is not directly under $DECISIONS_DIR/"
  [[ "$base" =~ ^([0-9][0-9][0-9][0-9])-([a-z0-9]+(-[a-z0-9]+)*)\.md$ ]] ||
    die "--rekey takes an existing $DECISIONS_DIR/NNNN-<slug>.md — got '$base'"
  old_id="${BASH_REMATCH[1]}"
  slug="${BASH_REMATCH[2]}"
  git ls-files --error-unmatch -- "$src" >/dev/null 2>&1 ||
    die "$src is not tracked — --rekey moves an already-committed ADR; use --create for a new one"

  if ((DRY_RUN)); then
    fetch_all_remote_branches || die "fetch failed — nothing was reserved; retry once the network is back"
    local new_id
    new_id="$(next_free_adr)"
    echo "  would reserve adr-$new_id, move $src to $DECISIONS_DIR/${new_id}-${slug}.md, rewrite its heading and index row, and rewrite inbound references to ADR $old_id"
    exit 0
  fi

  acquire_lock
  local new_id new_path new_base existing old_row new_row
  new_id="$(allocate_reservation)"
  new_path="$DECISIONS_DIR/${new_id}-${slug}.md"
  new_base="${new_id}-${slug}.md"
  existing=("$DECISIONS_DIR/${new_id}"-*.md)
  [[ -e "${existing[0]}" ]] &&
    die "$DECISIONS_DIR/${new_id}-* already exists (${existing[*]}) but adr-$new_id reserved as free — run .claude/bin/adr-audit.sh"

  # Every remaining detectable failure dies here, before anything on disk moves: the reservation
  # tag is the only thing spent if find_index_row or renumber_row rejects this state.
  old_row="$(find_index_row "$base")"
  new_row="$(renumber_row "$old_row" "$old_id" "$base" "$new_id" "$new_base")"

  git mv -- "$src" "$new_path" ||
    die "git mv $src → $new_path failed; adr-$new_id is reserved and the index is untouched — release the reservation by hand if you back out"
  rewrite_heading_number "$new_path" "$new_id" ||
    die "heading rewrite failed after moving $src to $new_path; adr-$new_id is reserved and the file is moved, but its heading and index row are not — finish by hand or back out the move"
  replace_index_row "$old_row" "$new_id" "$new_row" ||
    die "index update failed: adr-$new_id is reserved, $src is moved to $new_path, and its heading now reads ADR $new_id, but $README was not updated and still shows ADR $old_id for it — fix $README by hand"

  echo "→ rekeyed ADR $old_id → ADR $new_id"
  echo "  $new_path"

  # A shared-number rekey (the case --rekey exists for) means some other file may still legitimately
  # claim $old_id after this move. Attribution by link target (rewrite_refs_for_file) is what makes
  # rewriting safe anyway: a mention that names $new_base's old path exactly is rewritten regardless
  # of who else claims the number, while a bare mention with no link attributing it stays genuinely
  # ambiguous and is left for scan_remaining_mentions to report below.
  local other_claimants=("$DECISIONS_DIR/${old_id}"-*.md)
  # NOT an adr_tmp() sibling: this collector is never mv'd anywhere, so it doesn't need the
  # same-filesystem guarantee adr_tmp's naming exists for, and — unlike a sibling of $README or an
  # ADR body — it must not sit inside $ROOT at all. rewrite_refs, rewrite_refs_for_file and
  # scan_remaining_mentions all walk the whole tree below $ROOT (excluding only .git, node_modules
  # and fixtures), and a collected roadmap hit can itself contain $old_id's four digits (e.g. a
  # roadmap file whose path or line happens to include them) — a collector living inside that tree
  # would then be walked and reported by scan_remaining_mentions as a "check by hand" mention
  # anchored at a file on_exit is about to delete. mktemp under the system temp dir sidesteps that
  # outright, the same way witness_exit's own temp does. Registered in TMP_FILES directly (not via
  # adr_tmp, which computes a path relative to $ROOT) so on_exit's cleanup_tmps still removes it on
  # every exit path — die, a real crash, ^C — not just the happy path.
  local roadmap_hits
  roadmap_hits="$(mktemp "${TMPDIR:-/tmp}/adr-rekey-roadmap.XXXXXX")" ||
    die "mktemp failed while preparing the roadmap-mentions collector"
  TMP_FILES+=("$roadmap_hits")
  if [[ -e "${other_claimants[0]}" ]]; then
    echo "→ ADR $old_id is still claimed by:"
    printf '%s\n' "${other_claimants[@]}" | sed 's/^/  /'
    local touched
    touched="$(rewrite_refs_for_file "$old_id" "$new_id" "$base" "$new_base" "$roadmap_hits")"
    if [[ -n "$touched" ]]; then
      echo "→ rewrote inbound references attributable to $base:"
      printf '%s\n' "$touched" | sed 's/^/  /'
    fi
    echo "→ mentions of ADR $old_id not attributed to $base by a link target are left alone — see below"
  else
    local touched
    touched="$(rewrite_refs "$old_id" "$new_id" "$roadmap_hits")"
    if [[ -n "$touched" ]]; then
      echo "→ rewrote inbound references:"
      printf '%s\n' "$touched" | sed 's/^/  /'
    fi
  fi
  if [[ -s "$roadmap_hits" ]]; then
    echo "→ roadmap files mention ADR $old_id and were NOT edited (single-writer rule — fix them in the primary checkout):"
    sed 's/^/  /' "$roadmap_hits"
  fi

  local remaining
  remaining="$(scan_remaining_mentions "$old_id")"
  if [[ -n "$remaining" ]]; then
    echo "→ check by hand — other mentions of $old_id not rewritten (may be unrelated to ADR $old_id):"
    printf '%s\n' "$remaining" | sed 's/^/  /'
  fi
}

release_mode() {
  [[ "$RELEASE_ID" =~ ^[0-9][0-9][0-9][0-9]$ ]] ||
    die "--release takes a 4-digit number like 0031 — got '$RELEASE_ID'"
  fetch_all_remote_branches || die "fetch failed — check the network and retry"
  local claimed f
  claimed="$(remote_decision_files | grep -E "/${RELEASE_ID}-[^/:]*\.md\$" | sed 's/^/    /' || true)"
  [[ -n "$claimed" ]] || claimed="$(
    for f in "$DECISIONS_DIR/${RELEASE_ID}"-*; do
      [[ -e "$f" ]] && printf '%s\n' "${f##*/}"
    done
  )"
  [[ -z "$claimed" ]] ||
    die "adr-$RELEASE_ID has a file on some ref — refusing to release a number that has a file:
$claimed"

  if ((DRY_RUN)); then
    echo "  would delete refs/tags/adr-$RELEASE_ID from origin"
    echo "  ! checked every remote branch, not just origin/main, but a purely local, unpushed branch carrying this number is still invisible to this check"
    exit 0
  fi

  # --no-verify: see the header — this delete is the CAS tag's teardown, not a code push.
  git push --no-verify origin --delete "refs/tags/adr-$RELEASE_ID" ||
    die "failed to delete refs/tags/adr-$RELEASE_ID — check with: git ls-remote --tags origin adr-$RELEASE_ID"
  echo "→ released adr-$RELEASE_ID"
  echo "  ! checked every remote branch, not just origin/main, but a purely local, unpushed branch carrying this number is still invisible to this check"
}

case "$MODE" in
  create) create_mode ;;
  rekey) rekey_mode ;;
  release) release_mode ;;
esac
