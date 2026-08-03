#!/usr/bin/env bash
#
# adr-selftest.sh — prove ADR number allocation is collision-free under concurrency.
#
#   adr-selftest.sh [N]     # N concurrent racers per phase, default 8
#
# Builds throwaway bare "origin"s and clones under mktemp -d and races concurrent
# `adr-alloc.sh --create` calls at them. It never touches this repo's working tree and never
# talks to the real origin. Two phases, both asserting N distinct numbers and zero collisions:
#
#   Phase A — independent clones. N racers, N separate clones. Every contest is a genuine
#             same-number collision, resolved only by the reservation tag's remote CAS — there
#             is no shared lock file to serialize these, so this is the whole design's proof.
#   Phase B — shared tree. N concurrent --create calls in ONE clone, the topology the intra-
#             checkout lock (ADR_LOCK_WITNESS) guards; also runs the mutual-exclusion witness
#             and fails if two holders are ever recorded at once.
#
# Two failure modes, and telling them apart is the whole point:
#   COLLISION  — two racers landed the SAME number, or the lock witness recorded two holders
#                present at once. The invariant is broken; this must never fire.
#   retry cap  — a racer exhausted its attempts. Nothing collided and nothing was lost, so this
#                bounds throughput, not correctness — reported, not failed.
#
# After the two concurrency phases, a set of regression checks proves specific fixed defects stay
# fixed: a live, unmerged reservation is not treated as abandoned by --release or adr-audit.sh
# --fetch (C1); insert_index_row does not drop a row when the README's table ends at EOF (C2);
# --create actually writes the ADR file and its index row, not just the tag (C3); a number claimed
# by two DIFFERENT files on two different remote refs is reported by adr-audit.sh --fetch, while
# the same file path appearing on several refs (a normal in-flight ADR PR) stays quiet (C4); and
# --rekey against a real index — including the duplicate-number state it exists to repair — moves
# exactly the row it should (C5, also checking the row landed inside the table, not past it) and
# rewrites inbound references by LINK TARGET, never by number: both link forms naming the rekeyed
# file are rewritten even with a same-numbered other claimant, that other claimant's own link is
# left alone, an unattributed bare number mention is reported but not touched, and roadmap/'s
# mention is reported but never edited (single-writer rule); leaves an unresolvable row untouched
# (C6); on the unambiguous single-claimant path every link AND the bare mention are rewritten,
# while roadmap/ is still only reported (C7); does not drop the re-keyed row when its table ends
# at EOF (C8, the rekey counterpart to C2); dies before mutating anything when the file being
# re-keyed itself has two index rows (C9); and an in-flight reservation — --create run but its file
# not yet pushed anywhere — is read as a distinct, non-failing class carrying the INFLIGHT header's
# own wording, with no --release offered while young, and still reported as abandoned, --release and
# all, once its tag ages past the check's floor; a reservation whose age can't be read at all (a
# lightweight tag, no tagger date to read) is a third, undated class that must never be called
# abandoned, even at a zero floor (C10); adr-provenance.sh catches a number that is free on
# origin/main AND free locally, yet already reserved by a tag belonging to a different, unmerged,
# unpushed branch — the cross-branch reservation topology — while still passing a branch that
# allocated its number honestly (C11); and, as a sibling phase rather than a C11 extension (these
# are defects in the CHECKER's own mechanics, not the branch-attribution topology C11 exercises),
# adr-provenance.sh does not miss a renamed ADR number the way git's default rename detection
# would, fails closed when its own $BASE does not resolve, --committed-only ignores an untracked
# stray file that pre-push would never actually push, a lightweight (non-annotated) reservation
# tag is rejected outright rather than merely warned about, and an annotated reservation tag
# carrying no branch= field is rejected outright rather than merely warned about (C12).
set -euo pipefail

N="${1:-8}"
if ! [[ "$N" =~ ^[0-9]+$ ]] || ((N < 2)); then
  echo "usage: adr-selftest.sh [N]   (N >= 2, default 8)" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ALLOC="$ROOT/.claude/bin/adr-alloc.sh"
AUDIT="$ROOT/.claude/bin/adr-audit.sh"
PROV="$ROOT/.claude/bin/adr-provenance.sh"
[[ -f "$ALLOC" ]] || { echo "✗ no adr-alloc.sh next to this script" >&2; exit 1; }
[[ -f "$AUDIT" ]] || { echo "✗ no adr-audit.sh next to this script" >&2; exit 1; }
[[ -f "$PROV" ]] || { echo "✗ no adr-provenance.sh next to this script" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git_q() { git -c user.name=selftest -c user.email=selftest@invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

TEMPLATE_BODY='# ADR NNNN — Title

- **Status:** Proposed | Accepted | Superseded by ADR NNNN
- **Date:** YYYY-MM-DD

## Context

Placeholder.

## Decision

Placeholder.

## Consequences

Placeholder.
'

# Builds a throwaway bare origin plus a seed clone carrying docs/decisions/ + a couple of seed
# ADRs (0001, 0002), pushed — so next_free_adr has real numbers to scan past, not an empty tree.
# mk_origin <phase-dir>
mk_origin() {
  local dir="$1"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  mkdir -p "$dir/seed/docs/decisions" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  cp "$ALLOC" "$dir/seed/.claude/bin/adr-alloc.sh"
  chmod +x "$dir/seed/.claude/bin/adr-alloc.sh"
  printf '%s' "$TEMPLATE_BODY" >"$dir/seed/docs/decisions/adr-template.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0001 — Seed one/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0001-seed-one.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0002 — Seed two/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0002-seed-two.md"
  cat >"$dir/seed/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main
}

# Clones <origin.git> into <dest> with the identity the allocator's git calls need.
mk_clone() {
  local origin="$1" dest="$2"
  git_q clone --quiet "$origin" "$dest"
  git -C "$dest" config user.name selftest
  git -C "$dest" config user.email selftest@invalid
  git -C "$dest" config commit.gpgsign false
  git -C "$dest" config core.hooksPath /dev/null
}

# adr-alloc.sh deliberately leaves an allocated ADR file uncommitted (the branch commits it at
# FINISH), so there is nothing landed on origin/main to scan the way roadmap-selftest.sh scans
# task ids — the reservation TAG is the only thing this design ever pushes. Each racer's own
# "→ allocated ADR NNNN" line is read back from its log, and cross-checked against the tag
# namespace on the origin: a racer that printed success but whose tag doesn't actually exist
# there would be a false-positive pass this check exists to catch.
# Sets LANDED_N / UNIQUE_N / LANDED_INDICES.
# report_landed <origin.git> <log-dir> <log-prefix> <expected-n>
report_landed() {
  local origin_git="$1" dir="$2" prefix="$3" expected="$4" i id remote_tags
  LANDED="" LANDED_INDICES=""
  for ((i = 1; i <= expected; i++)); do
    id="$(grep -oE '^→ allocated ADR [0-9][0-9][0-9][0-9]$' "$dir/$prefix-$i.log" 2>/dev/null |
      grep -oE '[0-9][0-9][0-9][0-9]$' || true)"
    if [[ -n "$id" ]]; then
      LANDED="$LANDED$id"$'\n'
      LANDED_INDICES="$LANDED_INDICES $i"
    fi
  done
  LANDED="$(printf '%s\n' "$LANDED" | sed '/^$/d' | sort)"
  LANDED_N="$(printf '%s\n' "$LANDED" | grep -c '^[0-9]' || true)"
  UNIQUE_N="$(printf '%s\n' "$LANDED" | sort -u | grep -c '^[0-9]' || true)"
  echo "  racers      : $expected"
  echo "  allocated   : $LANDED_N"
  echo "  unique ids  : $UNIQUE_N"
  printf '  ids         : %s\n' "$(printf '%s' "$LANDED" | tr '\n' ' ')"
  if ((UNIQUE_N != LANDED_N)); then
    echo "✗ COLLISION — $LANDED_N racers allocated but only $UNIQUE_N distinct numbers:" >&2
    printf '%s\n' "$LANDED" | uniq -d | sed 's/^/    /' >&2
    return 1
  fi
  remote_tags="$(git ls-remote --tags "$origin_git" 'refs/tags/adr-*' 2>/dev/null |
    sed -n 's|.*refs/tags/adr-\([0-9][0-9][0-9][0-9]\)$|\1|p' | sort -u)"
  for id in $LANDED; do
    printf '%s\n' "$remote_tags" | grep -qxF "$id" || {
      echo "✗ a racer reported ADR $id allocated but refs/tags/adr-$id does not exist on the origin — the reservation didn't stick" >&2
      return 1
    }
  done
  return 0
}

# One line per racer that never landed, naming its OWN last "✗ "-prefixed reason.
# report_retry_cap <expected-n> <log-dir> <log-prefix>
report_retry_cap() {
  local expected="$1" dir="$2" prefix="$3" missing=0 i reason
  for ((i = 1; i <= expected; i++)); do
    if [[ " $LANDED_INDICES " != *" $i "* ]]; then
      missing=$((missing + 1))
      reason="$(grep '^✗ ' "$dir/$prefix-$i.log" 2>/dev/null | tail -1 || true)"
      echo "! $prefix $i did not land — ${reason:-no ✗-prefixed message found in its log}" >&2
    fi
  done
  echo "! $missing/$expected racer(s) did not land" >&2
}

# Fails if any (log, exit-code) pair shows a non-zero exit with no "✗ "-prefixed message — the
# exact signature of a `set -e` abort with no diagnostic.
# assert_no_silent_death <log1> <rc1> [<log2> <rc2> ...]
assert_no_silent_death() {
  local ok=0 log rc
  while (($#)); do
    log="$1"
    rc="$2"
    shift 2
    if ((rc != 0)) && ! grep -q '^✗ ' "$log"; then
      echo "✗ silent death — $log exited $rc with no ✗-prefixed message" >&2
      sed 's/^/    /' "$log" >&2
      ok=1
    fi
  done
  return "$ok"
}

# Fails if ADR_LOCK_WITNESS ever recorded two holders present at once.
# assert_no_witness_violations <witness-file>
assert_no_witness_violations() {
  local witness="$1"
  if [[ -s "$witness.violations" ]]; then
    echo "✗ COLLISION — the lock witness recorded overlapping holders:" >&2
    sed 's/^/    /' "$witness.violations" >&2
    return 1
  fi
  return 0
}

dump_logs() {
  local dir="$1" prefix="$2" n="$3" i=1
  while ((i <= n)); do
    echo "--- $prefix $i ---" >&2
    cat "$dir/$prefix-$i.log" >&2
    i=$((i + 1))
  done
}

# Backgrounds $2 --create racers, each allocating slug racer-<i>, and waits for all of them.
# $4.. names one clone directory per racer, or a single shared one repeated for every racer
# (the shared-tree topology B races in). Sets RACER_LOGS / RACER_RCS. $3, if non-empty, is
# forwarded as ADR_LOCK_WITNESS into each racer's environment.
# run_racers <log-dir> <count> <witness-or-empty> <racer-dir>...
run_racers() {
  local dir="$1" n="$2" witness="$3"
  shift 3
  local dirs=("$@") i racer_dir pids=() logs=()
  i=1
  while ((i <= n)); do
    if ((${#dirs[@]} == 1)); then racer_dir="${dirs[0]}"; else racer_dir="${dirs[$((i - 1))]}"; fi
    (
      cd "$racer_dir"
      if [[ -n "$witness" ]]; then
        ADR_LOCK_WITNESS="$witness" bash .claude/bin/adr-alloc.sh --create "racer-$i" --title "Racer $i"
      else
        bash .claude/bin/adr-alloc.sh --create "racer-$i" --title "Racer $i"
      fi
    ) >"$dir/racer-$i.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/racer-$i.log")
    i=$((i + 1))
  done
  local pid rc
  RACER_RCS=()
  for pid in "${pids[@]}"; do
    rc=0
    wait "$pid" || rc=$?
    RACER_RCS+=("$rc")
  done
  RACER_LOGS=("${logs[@]}")
}

# The shared verdict tail for both phases: report_landed, then the witness check (a real loss of
# mutual exclusion is the most serious of the two failure modes), then silent-death, then the
# landed-count floor.
# assert_phase <origin.git> <n> <log-dir> <witness-or-empty> <pass-msg> <log1> <rc1> [...]
assert_phase() {
  local origin_git="$1" n="$2" dir="$3" witness="$4" pass_msg="$5"
  shift 5

  echo
  if ! report_landed "$origin_git" "$dir" racer "$n"; then
    dump_logs "$dir" racer "$n"
    return 1
  fi

  if [[ -n "$witness" ]] && ! assert_no_witness_violations "$witness"; then
    dump_logs "$dir" racer "$n"
    return 1
  fi

  if ! assert_no_silent_death "$@"; then
    dump_logs "$dir" racer "$n"
    return 1
  fi

  if ((LANDED_N != n)); then
    echo
    report_retry_cap "$n" "$dir" racer
    dump_logs "$dir" racer "$n"
    return 1
  fi

  echo
  echo "✓ ${pass_msg//\$UNIQUE_N/$UNIQUE_N}"
  return 0
}

# ---------------------------------------------------------------------------
# Phase A — independent clones. Every contest is resolved by the remote rejecting a genuine
# same-number collision on the reservation tag: every racer starts from identical state and
# contends for the same next-free number, with no shared lock file between them at all.
# ---------------------------------------------------------------------------
phase_a() {
  echo "→ Phase A — independent clones ($N racers, $N clones, reservation-tag CAS only)"
  local dir="$TMP/phaseA"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  local i=1 clone_dirs=()
  while ((i <= N)); do
    mk_clone "$dir/origin.git" "$dir/w$i" || { echo "✗ mk_clone w$i failed" >&2; return 1; }
    clone_dirs+=("$dir/w$i")
    i=$((i + 1))
  done

  run_racers "$dir" "$N" "" "${clone_dirs[@]}"

  local pairs=() j=0
  while ((j < N)); do
    pairs+=("${RACER_LOGS[$j]}" "${RACER_RCS[$j]}")
    j=$((j + 1))
  done
  assert_phase "$dir/origin.git" "$N" "$dir" "" \
    "Phase A PASS — $N concurrent allocations across $N clones, \$UNIQUE_N distinct numbers, no collision" \
    "${pairs[@]}"
}

# ---------------------------------------------------------------------------
# Phase B — shared tree. N concurrent --create calls in ONE clone: proves the intra-checkout
# lock serializes the local scan-and-push loop, and that the witness never sees two holders.
# ---------------------------------------------------------------------------
phase_b() {
  echo "→ Phase B — shared tree ($N concurrent --create calls in one clone)"
  local dir="$TMP/phaseB"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  local witness="$dir/witness"
  run_racers "$dir" "$N" "$witness" "$dir/shared"

  local pairs=() j=0
  while ((j < N)); do
    pairs+=("${RACER_LOGS[$j]}" "${RACER_RCS[$j]}")
    j=$((j + 1))
  done
  assert_phase "$dir/origin.git" "$N" "$dir" "$witness" \
    "Phase B PASS — $N concurrent allocations in one clone, \$UNIQUE_N distinct numbers, no collision, no witness overlap" \
    "${pairs[@]}"
}

# ---------------------------------------------------------------------------
# Regression C1 — a live, unmerged reservation must not be treated as abandoned. Allocates on one
# clone, pushes that ADR to its own branch (never merged to main), then from a second clone
# asserts adr-audit.sh --fetch does NOT flag the reservation tag as stale and adr-alloc.sh
# --release REFUSES it. Judging in-use-ness from origin/main plus the local tree alone (the bug
# this proves fixed) makes every healthy in-flight PR indistinguishable from an abandoned one.
# ---------------------------------------------------------------------------
regression_c1_live_reservation_not_abandoned() {
  echo "→ Regression C1 — a live, unmerged reservation is not read as abandoned"
  local dir="$TMP/regressionC1"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  if ! (cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --create "live-reservation" --title "Live reservation") \
    >"$dir/create.log" 2>&1
  then
    echo "✗ Regression C1 FAIL — --create failed:" >&2
    cat "$dir/create.log" >&2
    return 1
  fi

  local id
  id="$(grep -oE '^→ allocated ADR [0-9][0-9][0-9][0-9]$' "$dir/create.log" | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$id" ]] || { echo "✗ Regression C1 FAIL — could not parse the allocated id:" >&2; cat "$dir/create.log" >&2; return 1; }

  git_q -C "$dir/w1" checkout --quiet -b "feature/live-$id"
  git_q -C "$dir/w1" add -A
  git_q -C "$dir/w1" commit --quiet -m "add ADR $id"
  git_q -C "$dir/w1" push --quiet origin "feature/live-$id"

  mk_clone "$dir/origin.git" "$dir/w2" || { echo "✗ mk_clone w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/w2/.claude/bin/adr-audit.sh"

  local audit_rc=0 audit_out
  audit_out="$(cd "$dir/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || audit_rc=$?
  if ((audit_rc != 0)); then
    echo "✗ Regression C1 FAIL — adr-audit.sh --fetch read the live, unmerged adr-$id reservation as abandoned:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi

  local release_rc=0 release_out
  release_out="$(cd "$dir/w2" && bash .claude/bin/adr-alloc.sh --release "$id" 2>&1)" || release_rc=$?
  if ((release_rc == 0)); then
    echo "✗ Regression C1 FAIL — adr-alloc.sh --release $id succeeded against a live, unmerged reservation:" >&2
    printf '%s\n' "$release_out" | sed 's/^/    /' >&2
    return 1
  fi

  echo "✓ Regression C1 PASS — adr-$id was recognized as live, not abandoned, by both checks"
}

# ---------------------------------------------------------------------------
# Regression C2 — insert_index_row must not drop a row when the README's table is the last thing
# in the file. Seeds a README whose table has no trailing "## Adding an ADR" section, runs
# --create against it, and asserts the new row actually landed.
# ---------------------------------------------------------------------------
regression_c2_insert_row_at_eof() {
  echo "→ Regression C2 — insert_index_row does not drop a row when the table ends at EOF"
  local dir="$TMP/regressionC2"
  mkdir -p "$dir/seed/docs/decisions" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  cp "$ALLOC" "$dir/seed/.claude/bin/adr-alloc.sh"
  chmod +x "$dir/seed/.claude/bin/adr-alloc.sh"
  printf '%s' "$TEMPLATE_BODY" >"$dir/seed/docs/decisions/adr-template.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0001 — Seed one/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0001-seed-one.md"
  cat >"$dir/seed/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
EOF
  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main

  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  if ! (cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --create "eof-table" --title "Eof table") \
    >"$dir/create.log" 2>&1
  then
    echo "✗ Regression C2 FAIL — --create failed against a README whose table ends at EOF:" >&2
    cat "$dir/create.log" >&2
    return 1
  fi

  if ! grep -qE '^\| \[0002\]\(0002-eof-table\.md\) \|' "$dir/w1/docs/decisions/README.md"; then
    echo "✗ Regression C2 FAIL — the index row for ADR 0002 was dropped (table ended at EOF):" >&2
    cat "$dir/w1/docs/decisions/README.md" >&2
    return 1
  fi

  echo "✓ Regression C2 PASS — the row landed even with no line following the table"
}

# ---------------------------------------------------------------------------
# Regression C3 — --create must write the ADR file and its index row, not just the reservation
# tag: both concurrency phases only ever check the tag namespace and the printed log line, so
# deleting create_mode's entire file-writing block would still leave them green.
# ---------------------------------------------------------------------------
regression_c3_create_writes_file_and_row() {
  echo "→ Regression C3 — --create writes the ADR file and its index row"
  local dir="$TMP/regressionC3"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  if ! (cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --create "writes-file" --title "Writes file") \
    >"$dir/create.log" 2>&1
  then
    echo "✗ Regression C3 FAIL — --create failed:" >&2
    cat "$dir/create.log" >&2
    return 1
  fi

  local id
  id="$(grep -oE '^→ allocated ADR [0-9][0-9][0-9][0-9]$' "$dir/create.log" | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$id" ]] || { echo "✗ Regression C3 FAIL — could not parse the allocated id:" >&2; cat "$dir/create.log" >&2; return 1; }

  local target="$dir/w1/docs/decisions/${id}-writes-file.md"
  if [[ ! -f "$target" ]]; then
    echo "✗ Regression C3 FAIL — $target was never written" >&2
    return 1
  fi
  grep -qxF "# ADR $id — Writes file" "$target" ||
    { echo "✗ Regression C3 FAIL — $target's heading was not stamped" >&2; return 1; }

  grep -qE "^\| \[$id\]\(${id}-writes-file\.md\) \|" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C3 FAIL — no index row for ADR $id in README.md" >&2; return 1; }

  echo "✓ Regression C3 PASS — $target and its index row were both written"
}
# ---------------------------------------------------------------------------
# Regression C4 — a number claimed by two DIFFERENT files on two different remote refs must be
# reported by adr-audit.sh --fetch. The shape it catches: one number allocated independently on two
# unmerged branches (two different slugs, same number), each branch clean on its own, and
# origin/main carrying only one of the two files — so the duplicate stays invisible until a rebase
# brings both files into one tree, where it surfaces as a merge conflict instead of an audit
# finding. Four sub-cases:
#   pos            — the double-claim shape itself, plus a pushed branch with no ADR files at all
#                     (sorted first in the ref walk) proving a ref with nothing to report is not
#                     mistaken for a walk-ending error.
#   local-collision — an UNCOMMITTED local file collides with a file on an unmerged remote branch
#                     (not main — a main-vs-local collision is already caught by the pre-existing
#                     same-checkout DUPES check above and would not exercise this one at all); pins
#                     the "(this checkout)" pseudo-ref down by name.
#   local-own       — the companion negative for local-collision: sitting ON a feature branch,
#                     holding that branch's own file locally at the SAME path the branch has (the
#                     ordinary state of every open ADR PR), must stay quiet.
#   main-collision  — a number already flagged by the same-checkout DUPES check (origin/main vs an
#                     uncommitted local file) must not ALSO be named a second time under the
#                     "different files on different refs" heading.
#   neg             — the same-path negative restated at the remote level: one file on both main
#                     and an unmerged branch is a normal in-flight edit, not a collision.
# ---------------------------------------------------------------------------
regression_c4_cross_branch_duplicate_number() {
  echo "→ Regression C4 — a number claimed by two files on two different refs is reported, one file on several refs is not"
  local dir="$TMP/regressionC4"
  mkdir -p "$dir/pos" "$dir/local-collision" "$dir/local-own" "$dir/main-collision" "$dir/neg"

  # --- positive: 0003 claimed by 0003-alpha.md on main and 0003-beta.md on an unmerged branch,
  # plus a pushed branch with no ADR files at all, named to sort before both in the ref walk ---
  mk_origin "$dir/pos" || { echo "✗ mk_origin (pos) failed" >&2; return 1; }
  mk_clone "$dir/pos/origin.git" "$dir/pos/w1" || { echo "✗ mk_clone pos/w1 failed" >&2; return 1; }

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Alpha/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/pos/w1/docs/decisions/0003-alpha.md"
  cat >"$dir/pos/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-alpha.md) | Alpha | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/pos/w1" add -A
  git_q -C "$dir/pos/w1" commit --quiet -m "add ADR 0003 alpha"
  git_q -C "$dir/pos/w1" push --quiet origin main

  git_q -C "$dir/pos/w1" checkout --quiet -b "aaa-no-adrs" main
  git_q -C "$dir/pos/w1" rm --quiet -r docs/decisions
  git_q -C "$dir/pos/w1" commit --quiet -m "aaa-no-adrs: drop docs/decisions entirely"
  git_q -C "$dir/pos/w1" push --quiet origin aaa-no-adrs
  git_q -C "$dir/pos/w1" checkout --quiet main

  local branch="feature/adr-0003-beta"
  git_q -C "$dir/pos/w1" checkout --quiet -b "$branch"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Beta/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/pos/w1/docs/decisions/0003-beta.md"
  cat >"$dir/pos/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-alpha.md) | Alpha | Accepted | 2026-01-01 |
| [0003](0003-beta.md) | Beta | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/pos/w1" add -A
  git_q -C "$dir/pos/w1" commit --quiet -m "add ADR 0003 beta"
  git_q -C "$dir/pos/w1" push --quiet origin "$branch"

  mk_clone "$dir/pos/origin.git" "$dir/pos/w2" || { echo "✗ mk_clone pos/w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/pos/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/pos/w2/.claude/bin/adr-audit.sh"

  local audit_rc=0 audit_out
  audit_out="$(cd "$dir/pos/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || audit_rc=$?

  if ((audit_rc == 0)); then
    echo "✗ Regression C4 FAIL — adr-audit.sh --fetch exited 0 even though ADR 0003 is claimed by 0003-alpha.md on main AND 0003-beta.md on $branch:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "docs/decisions/0003-alpha.md" <<<"$audit_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named docs/decisions/0003-alpha.md:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "docs/decisions/0003-beta.md" <<<"$audit_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named docs/decisions/0003-beta.md:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "$branch" <<<"$audit_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named the ref $branch that 0003-beta.md lives on:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "main" <<<"$audit_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named main, the ref 0003-alpha.md lives on:" >&2
    printf '%s\n' "$audit_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- local-collision: an unmerged remote branch carries 0003-alpha.md while this checkout has
  # an UNCOMMITTED docs/decisions/0003-local.md ---
  mk_origin "$dir/local-collision" || { echo "✗ mk_origin (local-collision) failed" >&2; return 1; }
  mk_clone "$dir/local-collision/origin.git" "$dir/local-collision/w1" || { echo "✗ mk_clone local-collision/w1 failed" >&2; return 1; }

  git_q -C "$dir/local-collision/w1" checkout --quiet -b "feature/adr-0003-remote"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Remote/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/local-collision/w1/docs/decisions/0003-alpha.md"
  cat >"$dir/local-collision/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-alpha.md) | Remote | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/local-collision/w1" add -A
  git_q -C "$dir/local-collision/w1" commit --quiet -m "add ADR 0003 remote"
  git_q -C "$dir/local-collision/w1" push --quiet origin "feature/adr-0003-remote"

  mk_clone "$dir/local-collision/origin.git" "$dir/local-collision/w2" || { echo "✗ mk_clone local-collision/w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/local-collision/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/local-collision/w2/.claude/bin/adr-audit.sh"

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Local/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/local-collision/w2/docs/decisions/0003-local.md"
  cat >"$dir/local-collision/w2/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-local.md) | Local | Accepted | 2026-01-01 |

## Adding an ADR
EOF

  local lc_rc=0 lc_out
  lc_out="$(cd "$dir/local-collision/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || lc_rc=$?
  if ((lc_rc == 0)); then
    echo "✗ Regression C4 FAIL — adr-audit.sh --fetch exited 0 even though 0003 is claimed by feature/adr-0003-remote's 0003-alpha.md AND this checkout's uncommitted 0003-local.md:" >&2
    printf '%s\n' "$lc_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "(this checkout)" <<<"$lc_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named the uncommitted local file with the (this checkout) pseudo-ref:" >&2
    printf '%s\n' "$lc_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "docs/decisions/0003-local.md" <<<"$lc_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but never named docs/decisions/0003-local.md:" >&2
    printf '%s\n' "$lc_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- local-own: sitting ON a feature branch, holding that branch's own new ADR locally at the
  # same path the branch has — the ordinary state of every open ADR PR — must stay quiet ---
  mk_origin "$dir/local-own" || { echo "✗ mk_origin (local-own) failed" >&2; return 1; }
  mk_clone "$dir/local-own/origin.git" "$dir/local-own/w1" || { echo "✗ mk_clone local-own/w1 failed" >&2; return 1; }

  git_q -C "$dir/local-own/w1" checkout --quiet -b "feature/adr-0003-mine"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Mine/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/local-own/w1/docs/decisions/0003-mine.md"
  cat >"$dir/local-own/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-mine.md) | Mine | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/local-own/w1" add -A
  git_q -C "$dir/local-own/w1" commit --quiet -m "add ADR 0003 mine"
  git_q -C "$dir/local-own/w1" push --quiet origin "feature/adr-0003-mine"

  mk_clone "$dir/local-own/origin.git" "$dir/local-own/w2" || { echo "✗ mk_clone local-own/w2 failed" >&2; return 1; }
  git_q -C "$dir/local-own/w2" checkout --quiet -b "feature/adr-0003-mine" "origin/feature/adr-0003-mine"
  cp "$AUDIT" "$dir/local-own/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/local-own/w2/.claude/bin/adr-audit.sh"

  local lo_rc=0 lo_out
  lo_out="$(cd "$dir/local-own/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || lo_rc=$?
  if ((lo_rc != 0)); then
    echo "✗ Regression C4 FAIL — sitting on feature/adr-0003-mine with its own 0003-mine.md checked out locally, the ordinary state of an open ADR PR, was misreported as a collision:" >&2
    printf '%s\n' "$lo_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- main-collision: origin/main's 0003-alpha.md and this checkout's UNCOMMITTED 0003-second.md
  # is already caught by the same-checkout DUPES check above; it must not be named again under the
  # cross-ref heading, which exists only for collisions DUPES cannot see ---
  mk_origin "$dir/main-collision" || { echo "✗ mk_origin (main-collision) failed" >&2; return 1; }
  mk_clone "$dir/main-collision/origin.git" "$dir/main-collision/w1" || { echo "✗ mk_clone main-collision/w1 failed" >&2; return 1; }

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Alpha/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/main-collision/w1/docs/decisions/0003-alpha.md"
  cat >"$dir/main-collision/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-alpha.md) | Alpha | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/main-collision/w1" add -A
  git_q -C "$dir/main-collision/w1" commit --quiet -m "add ADR 0003 alpha"
  git_q -C "$dir/main-collision/w1" push --quiet origin main

  mk_clone "$dir/main-collision/origin.git" "$dir/main-collision/w2" || { echo "✗ mk_clone main-collision/w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/main-collision/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/main-collision/w2/.claude/bin/adr-audit.sh"

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Second/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/main-collision/w2/docs/decisions/0003-second.md"
  cat >"$dir/main-collision/w2/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-alpha.md) | Alpha | Accepted | 2026-01-01 |
| [0003](0003-second.md) | Second | Accepted | 2026-01-01 |

## Adding an ADR
EOF

  local mc_rc=0 mc_out
  mc_out="$(cd "$dir/main-collision/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || mc_rc=$?
  if ((mc_rc == 0)); then
    echo "✗ Regression C4 FAIL — adr-audit.sh --fetch exited 0 even though origin/main's 0003-alpha.md collides with this checkout's uncommitted 0003-second.md:" >&2
    printf '%s\n' "$mc_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "numbers claimed by more than one file:" <<<"$mc_out"; then
    echo "✗ Regression C4 FAIL — the audit failed, but the same-checkout DUPES check never named the 0003 collision:" >&2
    printf '%s\n' "$mc_out" | sed 's/^/    /' >&2
    return 1
  fi
  if grep -qF "different files on different refs" <<<"$mc_out"; then
    echo "✗ Regression C4 FAIL — a number the DUPES check already named was ALSO reported under the cross-ref heading:" >&2
    printf '%s\n' "$mc_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- negative: 0003-same.md on main AND on an unmerged branch is a normal in-flight ADR PR ---
  mk_origin "$dir/neg" || { echo "✗ mk_origin (neg) failed" >&2; return 1; }
  mk_clone "$dir/neg/origin.git" "$dir/neg/w1" || { echo "✗ mk_clone neg/w1 failed" >&2; return 1; }

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Same/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/neg/w1/docs/decisions/0003-same.md"
  cat >"$dir/neg/w1/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [0003](0003-same.md) | Same | Accepted | 2026-01-01 |

## Adding an ADR
EOF
  git_q -C "$dir/neg/w1" add -A
  git_q -C "$dir/neg/w1" commit --quiet -m "add ADR 0003 same"
  git_q -C "$dir/neg/w1" push --quiet origin main

  git_q -C "$dir/neg/w1" checkout --quiet -b "feature/adr-0003-inflight"
  printf '%s\n' "Under review." >>"$dir/neg/w1/docs/decisions/0003-same.md"
  git_q -C "$dir/neg/w1" add -A
  git_q -C "$dir/neg/w1" commit --quiet -m "0003-same: address review comment"
  git_q -C "$dir/neg/w1" push --quiet origin "feature/adr-0003-inflight"

  mk_clone "$dir/neg/origin.git" "$dir/neg/w2" || { echo "✗ mk_clone neg/w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/neg/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/neg/w2/.claude/bin/adr-audit.sh"

  local neg_rc=0 neg_out
  neg_out="$(cd "$dir/neg/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || neg_rc=$?
  if ((neg_rc != 0)); then
    echo "✗ Regression C4 FAIL — 0003-same.md lives on main and on an unmerged branch, the SAME path — an ordinary in-flight ADR PR was misreported as a cross-branch duplicate:" >&2
    printf '%s\n' "$neg_out" | sed 's/^/    /' >&2
    return 1
  fi

  echo "✓ Regression C4 PASS — cross-branch, local-collision, and same-path cases were each judged correctly"
}

# ---------------------------------------------------------------------------
# Seeding shared by C5/C6/C7: a bare origin + seed carrying 0001 (unrelated), a
# 0002-alpha-decision.md file (the ADR every --rekey check below targets), and — via $2/$3/$4 —
# the specific duplicate-number, missing-row, or single-claimant index state each check needs.
# Factored out rather than copy-pasting mk_origin three times with slightly different seed data.
# When with_ref=1, docs/other/mentions.md carries the mention shapes the link-target attribution
# contract distinguishes — a plain link, a docs/decisions/-prefixed link, a hyphen-separator
# "[ADR-NNNN]" label link (pins that the two label paths, rewrite_refs and rewrite_refs_for_file,
# agree on preserving the separator instead of one of them normalizing it to a space), (when
# claimants=two) a link naming the OTHER claimant, and a bare "ADR NNNN" prose mention no link
# attributes — and roadmap/tasks/TASK-1-example.md carries a link mention too, standing in for the
# single-writer rule (roadmap/** is never edited by this tool, only ever reported).
# mk_rekey_origin <dir> <claimants: one|two> <rows: both|alpha-only|none> <with-ref: 0|1>
# ---------------------------------------------------------------------------
mk_rekey_origin() {
  local dir="$1" claimants="$2" rows="$3" with_ref="$4"
  mkdir -p "$dir/seed/docs/decisions" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  cp "$ALLOC" "$dir/seed/.claude/bin/adr-alloc.sh"
  chmod +x "$dir/seed/.claude/bin/adr-alloc.sh"
  printf '%s' "$TEMPLATE_BODY" >"$dir/seed/docs/decisions/adr-template.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0001 — Seed one/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0001-seed-one.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0002 — Alpha decision/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-02-02/' \
    >"$dir/seed/docs/decisions/0002-alpha-decision.md"
  if [[ "$claimants" == two ]]; then
    printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0002 — Beta decision/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-02-03/' \
      >"$dir/seed/docs/decisions/0002-beta-decision.md"
  fi

  {
    printf '%s\n' '# Architecture decision records' '' '## Index' '' \
      '| ADR | Title | Status | Date |' '| --- | --- | --- | --- |' \
      '| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |'
    case "$rows" in
      both)
        printf '%s\n' '| [0002](0002-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |' \
          '| [0002](0002-beta-decision.md) | Beta decision | Accepted | 2026-02-03 |'
        ;;
      alpha-only) printf '%s\n' '| [0002](0002-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |' ;;
      none) : ;;
    esac
    printf '%s\n' '' '## Adding an ADR'
  } >"$dir/seed/docs/decisions/README.md"

  if ((with_ref)); then
    mkdir -p "$dir/seed/docs/other" "$dir/seed/roadmap/tasks"
    {
      printf '%s\n' 'Alpha link: [ADR 0002](0002-alpha-decision.md).'
      printf '%s\n' 'Alpha path link: [ADR 0002](docs/decisions/0002-alpha-decision.md).'
      printf '%s\n' 'Alpha hyphen link: [ADR-0002](0002-alpha-decision.md).'
      if [[ "$claimants" == two ]]; then
        printf '%s\n' 'Beta link: [ADR 0002](0002-beta-decision.md).'
      fi
      printf '%s\n' 'Bare mention: ADR 0002 decided this.'
    } >"$dir/seed/docs/other/mentions.md"
    printf 'Refs [ADR 0002](0002-alpha-decision.md).\n' >"$dir/seed/roadmap/tasks/TASK-1-example.md"
  fi

  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main
}

# ---------------------------------------------------------------------------
# Regression C5 — a duplicate-number rekey completes and the index ends up correct, and inbound
# references are attributed by LINK TARGET, never by number. Seeds the exact state --rekey exists
# to repair: two files both claiming 0002, plus mentions.md's reference shapes. Asserts the
# move is atomic over the index (the other claimant's row is untouched, the moved file gets the
# only new row, and that row sits inside the table, not appended past it); that every link form
# naming the rekeyed file (plain, docs/decisions/-prefixed, and the hyphen-separator
# "[ADR-NNNN]" label) is rewritten even though the number is shared, the hyphen form specifically
# pinning that rewrite_refs_for_file preserves the separator instead of normalizing it to a space;
# that the link naming the OTHER claimant is left byte-identical; that the bare, unattributed
# "ADR 0002" mention is left byte-identical but its own line is named under "check by hand" (not
# merely its file, which the beta claimant's own untouched link would also satisfy); that the
# "rewrote inbound references attributable to <base>:" report heading is present; and that
# roadmap/tasks/TASK-1-example.md — the single-writer rule's domain — is left byte-identical but
# named inside the "roadmap files … were NOT edited" section specifically, not merely somewhere in
# the output (the generic "check by hand" tail would otherwise also print that path and make the
# assertion unable to tell the two apart).
# ---------------------------------------------------------------------------
regression_c5_rekey_duplicate() {
  echo "→ Regression C5 — a duplicate-number rekey completes and the index is correct"
  local dir="$TMP/regressionC5"
  mkdir -p "$dir"
  mk_rekey_origin "$dir" two both 1 || { echo "✗ mk_rekey_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/w1/.claude/bin/adr-audit.sh"
  chmod +x "$dir/w1/.claude/bin/adr-audit.sh"

  local beta_row roadmap_before beta_heading_before
  beta_row="$(grep -E '^\| \[0002\]\(0002-beta-decision\.md\)' "$dir/w1/docs/decisions/README.md")"
  roadmap_before="$(cat "$dir/w1/roadmap/tasks/TASK-1-example.md")"
  beta_heading_before="$(head -1 "$dir/w1/docs/decisions/0002-beta-decision.md")"

  local rc=0 out
  out="$(cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --rekey --file docs/decisions/0002-alpha-decision.md 2>&1)" || rc=$?
  if ((rc != 0)); then
    echo "✗ Regression C5 FAIL — --rekey against a duplicate-number index exited $rc:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi

  local new_id
  new_id="$(printf '%s\n' "$out" | grep -oE '^→ rekeyed ADR 0002 → ADR [0-9][0-9][0-9][0-9]$' | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$new_id" ]] || { echo "✗ Regression C5 FAIL — could not parse the new id from:" >&2; printf '%s\n' "$out" >&2; return 1; }

  grep -qxF "$beta_row" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C5 FAIL — the other claimant's row changed:" >&2; cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  [[ -f "$dir/w1/docs/decisions/0002-beta-decision.md" ]] ||
    { echo "✗ Regression C5 FAIL — the other claimant's file moved from its original path" >&2; return 1; }
  local beta_heading_after
  beta_heading_after="$(head -1 "$dir/w1/docs/decisions/0002-beta-decision.md")"
  [[ "$beta_heading_after" == "$beta_heading_before" ]] ||
    { echo "✗ Regression C5 FAIL — the other claimant's heading was rewritten:" >&2
      printf 'before: %s\nafter:  %s\n' "$beta_heading_before" "$beta_heading_after" >&2; return 1; }

  local new_row_count total_rows
  new_row_count="$(grep -cxF "| [$new_id](${new_id}-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |" \
    "$dir/w1/docs/decisions/README.md")"
  [[ "$new_row_count" -eq 1 ]] ||
    { echo "✗ Regression C5 FAIL — the re-keyed row is not present exactly once (found $new_row_count):" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  local sep_line end_line row_line
  sep_line="$(grep -nxF '| --- | --- | --- | --- |' "$dir/w1/docs/decisions/README.md" | head -1 | cut -d: -f1)"
  end_line="$(grep -nxF '## Adding an ADR' "$dir/w1/docs/decisions/README.md" | head -1 | cut -d: -f1)"
  row_line="$(grep -nxF "| [$new_id](${new_id}-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |" \
    "$dir/w1/docs/decisions/README.md" | head -1 | cut -d: -f1)"
  [[ -n "$sep_line" && -n "$end_line" && -n "$row_line" ]] ||
    { echo "✗ Regression C5 FAIL — could not locate the separator/row/table-end markers to check placement" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }
  ((row_line > sep_line && row_line < end_line)) ||
    { echo "✗ Regression C5 FAIL — the re-keyed row landed outside the table (sep=$sep_line row=$row_line end=$end_line):" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  total_rows="$(grep -cE '^\| \[[0-9][0-9][0-9][0-9]\]\(' "$dir/w1/docs/decisions/README.md")"
  [[ "$total_rows" -eq 3 ]] ||
    { echo "✗ Regression C5 FAIL — row count changed (expected 3, found $total_rows):" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  [[ -f "$dir/w1/docs/decisions/${new_id}-alpha-decision.md" ]] ||
    { echo "✗ Regression C5 FAIL — ${new_id}-alpha-decision.md was not created" >&2; return 1; }
  [[ ! -e "$dir/w1/docs/decisions/0002-alpha-decision.md" ]] ||
    { echo "✗ Regression C5 FAIL — 0002-alpha-decision.md still exists after the move" >&2; return 1; }
  grep -qxF "# ADR $new_id — Alpha decision" "$dir/w1/docs/decisions/${new_id}-alpha-decision.md" ||
    { echo "✗ Regression C5 FAIL — the moved file's heading was not rewritten" >&2; return 1; }

  local audit_rc=0 audit_out
  audit_out="$(cd "$dir/w1" && bash .claude/bin/adr-audit.sh 2>&1)" || audit_rc=$?
  ((audit_rc == 0)) ||
    { echo "✗ Regression C5 FAIL — adr-audit.sh is unhappy with the result:" >&2
      printf '%s\n' "$audit_out" | sed 's/^/    /' >&2; return 1; }

  if find "$dir/w1/docs/decisions" -name '*.tmp*' | grep -q .; then
    echo "✗ Regression C5 FAIL — a temp file survived under docs/decisions/:" >&2
    find "$dir/w1/docs/decisions" -name '*.tmp*' >&2
    return 1
  fi

  grep -qxF "Alpha link: [ADR $new_id](${new_id}-alpha-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C5 FAIL — the plain link naming the rekeyed file was not rewritten to ADR $new_id:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }
  grep -qxF "Alpha path link: [ADR $new_id](docs/decisions/${new_id}-alpha-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C5 FAIL — the docs/decisions/-prefixed link naming the rekeyed file was not rewritten to ADR $new_id:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }
  grep -qxF "Alpha hyphen link: [ADR-$new_id](${new_id}-alpha-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C5 FAIL — the hyphen-separator label link was not rewritten preserving the hyphen:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }

  grep -qxF "Beta link: [ADR 0002](0002-beta-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C5 FAIL — the link naming the OTHER claimant's file was touched:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }

  grep -qxF "Bare mention: ADR 0002 decided this." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C5 FAIL — the bare, unattributed mention was rewritten despite no link attributing it:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }

  printf '%s\n' "$out" | grep -qE "^→ rewrote inbound references attributable to 0002-alpha-decision\\.md:" ||
    { echo "✗ Regression C5 FAIL — no \"rewrote inbound references attributable to\" report heading in the output:" >&2
      printf '%s\n' "$out" >&2; return 1; }

  local check_by_hand
  check_by_hand="$(printf '%s\n' "$out" | awk '/check by hand/,0')"
  printf '%s\n' "$check_by_hand" | grep -qF "Bare mention: ADR 0002 decided this." ||
    { echo "✗ Regression C5 FAIL — the bare mention's own line was not named under \"check by hand\" in the output:" >&2
      printf '%s\n' "$out" >&2; return 1; }

  [[ "$(cat "$dir/w1/roadmap/tasks/TASK-1-example.md")" == "$roadmap_before" ]] ||
    { echo "✗ Regression C5 FAIL — roadmap/tasks/TASK-1-example.md was edited (violates the single-writer rule):" >&2
      cat "$dir/w1/roadmap/tasks/TASK-1-example.md" >&2; return 1; }
  printf '%s\n' "$out" | grep -qE '^→ roadmap files mention ADR 0002 and were NOT edited' ||
    { echo "✗ Regression C5 FAIL — the roadmap-mentions report heading is missing from the output:" >&2
      printf '%s\n' "$out" >&2; return 1; }
  local roadmap_section
  roadmap_section="$(printf '%s\n' "$out" | awk '
    /^→ roadmap files mention ADR 0002 and were NOT edited/ { f = 1 }
    f && /^→ check by hand/ { exit }
    f { print }
  ')"
  printf '%s\n' "$roadmap_section" | grep -qF "roadmap/tasks/TASK-1-example.md" ||
    { echo "✗ Regression C5 FAIL — roadmap/tasks/TASK-1-example.md's mention was not reported under the roadmap heading:" >&2
      printf '%s\n' "$out" >&2; return 1; }

  echo "✓ Regression C5 PASS — ADR 0002 → ADR $new_id: index correct, link-attributed mentions rewritten, other claimant and roadmap untouched"
}

# ---------------------------------------------------------------------------
# Regression C6 — a --rekey that cannot resolve its own index row must change nothing. Seeds an
# index with no row at all for the target file (find_index_row's 0-match death), which happens
# before git mv, before the heading rewrite, before the index is touched — so nothing on disk
# should differ from before the attempt.
# ---------------------------------------------------------------------------
regression_c6_rekey_unresolvable() {
  echo "→ Regression C6 — an unresolvable row changes nothing"
  local dir="$TMP/regressionC6"
  mkdir -p "$dir"
  mk_rekey_origin "$dir" one none 0 || { echo "✗ mk_rekey_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  local readme_before="$dir/readme-before" heading_before
  cp "$dir/w1/docs/decisions/README.md" "$readme_before"
  heading_before="$(head -1 "$dir/w1/docs/decisions/0002-alpha-decision.md")"

  local rc=0 out
  out="$(cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --rekey --file docs/decisions/0002-alpha-decision.md 2>&1)" || rc=$?
  if ((rc == 0)); then
    echo "✗ Regression C6 FAIL — --rekey against an index with no row for the target file exited 0:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi

  printf '%s\n' "$out" | grep -q '^✗ ' ||
    { echo "✗ Regression C6 FAIL — no ✗-prefixed message in the output:" >&2; printf '%s\n' "$out" >&2; return 1; }

  cmp -s "$readme_before" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C6 FAIL — README.md changed:" >&2
      diff "$readme_before" "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  [[ -f "$dir/w1/docs/decisions/0002-alpha-decision.md" ]] ||
    { echo "✗ Regression C6 FAIL — the source file no longer exists at its original path" >&2; return 1; }
  [[ "$(head -1 "$dir/w1/docs/decisions/0002-alpha-decision.md")" == "$heading_before" ]] ||
    { echo "✗ Regression C6 FAIL — the source file's heading changed" >&2; return 1; }

  if find "$dir/w1/docs/decisions" -name '*.tmp*' | grep -q .; then
    echo "✗ Regression C6 FAIL — a temp file survived under docs/decisions/:" >&2
    find "$dir/w1/docs/decisions" -name '*.tmp*' >&2
    return 1
  fi

  echo "✓ Regression C6 PASS — the unresolvable rekey died before touching anything"
}

# ---------------------------------------------------------------------------
# Regression C7 — the opposite of C5: when the old number has exactly one claimant, attribution by
# link target is unambiguous for every link-shaped mention AND the bare prose mention (nothing else
# could plausibly claim it), so all of them are rewritten. Seeds a single file claiming 0002 plus
# mentions.md's plain link, docs/decisions/-prefixed link, and bare mention. roadmap/'s mention
# still must not be edited — the single-writer rule holds regardless of ambiguity — but is reported.
# ---------------------------------------------------------------------------
regression_c7_rekey_unambiguous() {
  echo "→ Regression C7 — an unambiguous rekey does rewrite references"
  local dir="$TMP/regressionC7"
  mkdir -p "$dir"
  mk_rekey_origin "$dir" one alpha-only 1 || { echo "✗ mk_rekey_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/w1/.claude/bin/adr-audit.sh"
  chmod +x "$dir/w1/.claude/bin/adr-audit.sh"

  local roadmap_before
  roadmap_before="$(cat "$dir/w1/roadmap/tasks/TASK-1-example.md")"

  local rc=0 out
  out="$(cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --rekey --file docs/decisions/0002-alpha-decision.md 2>&1)" || rc=$?
  if ((rc != 0)); then
    echo "✗ Regression C7 FAIL — --rekey exited $rc:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi

  local new_id
  new_id="$(printf '%s\n' "$out" | grep -oE '^→ rekeyed ADR 0002 → ADR [0-9][0-9][0-9][0-9]$' | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$new_id" ]] || { echo "✗ Regression C7 FAIL — could not parse the new id from:" >&2; printf '%s\n' "$out" >&2; return 1; }

  grep -qxF "Alpha link: [ADR $new_id](${new_id}-alpha-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C7 FAIL — the plain link was not rewritten to ADR $new_id:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }
  grep -qxF "Alpha path link: [ADR $new_id](docs/decisions/${new_id}-alpha-decision.md)." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C7 FAIL — the docs/decisions/-prefixed link was not rewritten to ADR $new_id:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }
  grep -qxF "Bare mention: ADR $new_id decided this." "$dir/w1/docs/other/mentions.md" ||
    { echo "✗ Regression C7 FAIL — the bare mention was not rewritten to ADR $new_id despite the number being unambiguous:" >&2
      cat "$dir/w1/docs/other/mentions.md" >&2; return 1; }

  printf '%s\n' "$out" | grep -q '^→ rewrote inbound references:' ||
    { echo "✗ Regression C7 FAIL — no \"rewrote inbound references\" report in the output:" >&2
      printf '%s\n' "$out" >&2; return 1; }

  [[ "$(cat "$dir/w1/roadmap/tasks/TASK-1-example.md")" == "$roadmap_before" ]] ||
    { echo "✗ Regression C7 FAIL — roadmap/tasks/TASK-1-example.md was edited (violates the single-writer rule):" >&2
      cat "$dir/w1/roadmap/tasks/TASK-1-example.md" >&2; return 1; }
  printf '%s\n' "$out" | grep -qE '^→ roadmap files mention ADR 0002 and were NOT edited' ||
    { echo "✗ Regression C7 FAIL — the roadmap-mentions report heading is missing from the output:" >&2
      printf '%s\n' "$out" >&2; return 1; }
  local roadmap_section
  roadmap_section="$(printf '%s\n' "$out" | awk '
    /^→ roadmap files mention ADR 0002 and were NOT edited/ { f = 1 }
    f && /^→ check by hand/ { exit }
    f { print }
  ')"
  printf '%s\n' "$roadmap_section" | grep -qF "roadmap/tasks/TASK-1-example.md" ||
    { echo "✗ Regression C7 FAIL — roadmap/tasks/TASK-1-example.md's mention was not reported under the roadmap heading:" >&2
      printf '%s\n' "$out" >&2; return 1; }

  grep -qE "^\| \[$new_id\]\(${new_id}-alpha-decision\.md\) \|" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C7 FAIL — the index row did not move to ADR $new_id:" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  local audit_rc=0 audit_out
  audit_out="$(cd "$dir/w1" && bash .claude/bin/adr-audit.sh 2>&1)" || audit_rc=$?
  ((audit_rc == 0)) ||
    { echo "✗ Regression C7 FAIL — adr-audit.sh is unhappy with the result:" >&2
      printf '%s\n' "$audit_out" | sed 's/^/    /' >&2; return 1; }

  echo "✓ Regression C7 PASS — ADR 0002 → ADR $new_id: link and bare mentions rewritten, roadmap untouched and reported"
}

# ---------------------------------------------------------------------------
# Regression C8 — the rekey counterpart to C2: replace_index_row must not drop the re-keyed row
# when the table it lands in ends at EOF. mk_rekey_origin always appends a trailing "## Adding an
# ADR" section, so this seeds its own README (0001, then the 0002 row as the file's last line) to
# get the shape C2 covers for insert_index_row but this branch never exercised for --rekey.
# ---------------------------------------------------------------------------
regression_c8_rekey_row_at_eof() {
  echo "→ Regression C8 — replace_index_row does not drop the row when the table ends at EOF"
  local dir="$TMP/regressionC8"
  mkdir -p "$dir/seed/docs/decisions" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  cp "$ALLOC" "$dir/seed/.claude/bin/adr-alloc.sh"
  chmod +x "$dir/seed/.claude/bin/adr-alloc.sh"
  printf '%s' "$TEMPLATE_BODY" >"$dir/seed/docs/decisions/adr-template.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0001 — Seed one/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0001-seed-one.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0002 — Alpha decision/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-02-02/' \
    >"$dir/seed/docs/decisions/0002-alpha-decision.md"
  cat >"$dir/seed/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |
EOF
  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main

  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  local rc=0 out
  out="$(cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --rekey --file docs/decisions/0002-alpha-decision.md 2>&1)" || rc=$?
  if ((rc != 0)); then
    echo "✗ Regression C8 FAIL — --rekey against a README whose table ends at EOF exited $rc:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi

  local new_id
  new_id="$(printf '%s\n' "$out" | grep -oE '^→ rekeyed ADR 0002 → ADR [0-9][0-9][0-9][0-9]$' | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$new_id" ]] || { echo "✗ Regression C8 FAIL — could not parse the new id from:" >&2; printf '%s\n' "$out" >&2; return 1; }

  grep -qE "^\| \[$new_id\]\(${new_id}-alpha-decision\.md\) \|" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C8 FAIL — the re-keyed row was dropped (table ended at EOF):" >&2
      cat "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  echo "✓ Regression C8 PASS — the row landed even with no line following the table"
}

# ---------------------------------------------------------------------------
# Regression C9 — find_index_row must die on an index carrying two rows for the SAME basename
# before any mutation. A different corruption shape than C5's two-files-one-number: here the file
# being re-keyed itself has a duplicate row, so there is no unambiguous "the row" to move.
# ---------------------------------------------------------------------------
regression_c9_find_index_row_ambiguous() {
  echo "→ Regression C9 — two index rows for the same file die before mutating anything"
  local dir="$TMP/regressionC9"
  mkdir -p "$dir/seed/docs/decisions" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  cp "$ALLOC" "$dir/seed/.claude/bin/adr-alloc.sh"
  chmod +x "$dir/seed/.claude/bin/adr-alloc.sh"
  printf '%s' "$TEMPLATE_BODY" >"$dir/seed/docs/decisions/adr-template.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0001 — Seed one/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-01/' \
    >"$dir/seed/docs/decisions/0001-seed-one.md"
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0002 — Alpha decision/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-02-02/' \
    >"$dir/seed/docs/decisions/0002-alpha-decision.md"
  cat >"$dir/seed/docs/decisions/README.md" <<'EOF'
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-alpha-decision.md) | Alpha decision | Accepted | 2026-02-02 |
| [0002](0002-alpha-decision.md) | Alpha decision (dup row) | Accepted | 2026-02-02 |

## Adding an ADR
EOF
  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main

  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  local readme_before="$dir/readme-before" heading_before
  cp "$dir/w1/docs/decisions/README.md" "$readme_before"
  heading_before="$(head -1 "$dir/w1/docs/decisions/0002-alpha-decision.md")"

  local rc=0 out
  out="$(cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --rekey --file docs/decisions/0002-alpha-decision.md 2>&1)" || rc=$?
  if ((rc == 0)); then
    echo "✗ Regression C9 FAIL — --rekey against a doubly-indexed file exited 0:" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi

  printf '%s\n' "$out" | grep -q '^✗ ' ||
    { echo "✗ Regression C9 FAIL — no ✗-prefixed message in the output:" >&2; printf '%s\n' "$out" >&2; return 1; }

  cmp -s "$readme_before" "$dir/w1/docs/decisions/README.md" ||
    { echo "✗ Regression C9 FAIL — README.md changed:" >&2
      diff "$readme_before" "$dir/w1/docs/decisions/README.md" >&2; return 1; }

  [[ -f "$dir/w1/docs/decisions/0002-alpha-decision.md" ]] ||
    { echo "✗ Regression C9 FAIL — the source file no longer exists at its original path" >&2; return 1; }
  [[ "$(head -1 "$dir/w1/docs/decisions/0002-alpha-decision.md")" == "$heading_before" ]] ||
    { echo "✗ Regression C9 FAIL — the source file's heading changed" >&2; return 1; }

  if find "$dir/w1/docs/decisions" -name '*.tmp*' | grep -q .; then
    echo "✗ Regression C9 FAIL — a temp file survived under docs/decisions/:" >&2
    find "$dir/w1/docs/decisions" -name '*.tmp*' >&2
    return 1
  fi

  echo "✓ Regression C9 PASS — the ambiguous index died before touching anything"
}

# ---------------------------------------------------------------------------
# Regression C10 — an in-flight reservation must not be read as abandoned while it is still young,
# and must still be caught once it is old; a reservation whose age can't be read at all must never
# be called abandoned, not even at a zero floor. --create tags the number before writing anything,
# and the file only becomes visible to another checkout once the branch is pushed at FINISH — often
# an hour later — so a reservation with no file on any ref is the ordinary shape of someone else's
# --create still running, not proof of abandonment. Allocates in w1 and deliberately stops right
# after --create (no commit, no push): from w2 that reservation has no file anywhere, exactly what
# a live --create looks like mid-flight. Also pushes a LIGHTWEIGHT tag, adr-0099 — a number no file
# claims and --create will not have taken — straight from w1: a lightweight tag has objecttype
# commit and no tagger date, so reservation_age_seconds can never date it, the undated class.
# Asserts adr-audit.sh --fetch treats the --create'd reservation as a note carrying the INFLIGHT
# header's own wording, not a failure, with no --release offered, and separately names adr-0099
# with the same non-failing exit; then re-runs with --max-reservation-age 0 to prove the --create'd
# reservation is now reported as abandoned, --release and all, while adr-0099 — still undated — is
# NOT: an unreadable age must stay a note even when the floor drops to zero.
# ---------------------------------------------------------------------------
regression_c10_in_flight_reservation_not_abandoned() {
  echo "→ Regression C10 — an in-flight reservation is not read as abandoned, an aged one still is, an undated one never is"
  local dir="$TMP/regressionC10"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }

  if ! (cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --create "in-flight" --title "In flight") \
    >"$dir/create.log" 2>&1
  then
    echo "✗ Regression C10 FAIL — --create failed:" >&2
    cat "$dir/create.log" >&2
    return 1
  fi

  local id
  id="$(grep -oE '^→ allocated ADR [0-9][0-9][0-9][0-9]$' "$dir/create.log" | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$id" ]] || { echo "✗ Regression C10 FAIL — could not parse the allocated id:" >&2; cat "$dir/create.log" >&2; return 1; }

  # Deliberately nothing else happens in w1: the ADR file --create wrote stays uncommitted, so
  # there is nothing about it on any remote ref — the in-flight shape this check exists to prove.

  # A LIGHTWEIGHT tag, at a number no file claims and --create will not have taken: no tagger date,
  # so reservation_age_seconds can never date it — the undated class, distinct from in-flight.
  git_q -C "$dir/w1" tag adr-0099 main
  git_q -C "$dir/w1" push --quiet origin adr-0099

  mk_clone "$dir/origin.git" "$dir/w2" || { echo "✗ mk_clone w2 failed" >&2; return 1; }
  cp "$AUDIT" "$dir/w2/.claude/bin/adr-audit.sh"
  chmod +x "$dir/w2/.claude/bin/adr-audit.sh"

  local young_rc=0 young_out
  young_out="$(cd "$dir/w2" && bash .claude/bin/adr-audit.sh --fetch 2>&1)" || young_rc=$?
  if ((young_rc != 0)); then
    echo "✗ Regression C10 FAIL — adr-audit.sh --fetch read a seconds-old reservation (adr-$id) as abandoned:" >&2
    printf '%s\n' "$young_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-$id" <<<"$young_out"; then
    echo "✗ Regression C10 FAIL — the in-flight reservation adr-$id was silently dropped, not reported as its own class:" >&2
    printf '%s\n' "$young_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "in flight looks exactly like this" <<<"$young_out"; then
    echo "✗ Regression C10 FAIL — the young run's output didn't carry the INFLIGHT class's own wording, so it can't be told apart from the undated class:" >&2
    printf '%s\n' "$young_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-0099" <<<"$young_out"; then
    echo "✗ Regression C10 FAIL — the undated reservation adr-0099 was silently dropped, not reported as its own class:" >&2
    printf '%s\n' "$young_out" | sed 's/^/    /' >&2
    return 1
  fi
  if grep -qF -- "--release" <<<"$young_out"; then
    echo "✗ Regression C10 FAIL — the destructive --release remedy was offered for a young or undated reservation:" >&2
    printf '%s\n' "$young_out" | sed 's/^/    /' >&2
    return 1
  fi

  local old_rc=0 old_out
  old_out="$(cd "$dir/w2" && bash .claude/bin/adr-audit.sh --fetch --max-reservation-age 0 2>&1)" || old_rc=$?
  if ((old_rc == 0)); then
    echo "✗ Regression C10 FAIL — adr-audit.sh --fetch --max-reservation-age 0 exited 0 for a reservation that should now read as abandoned:" >&2
    printf '%s\n' "$old_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-$id" <<<"$old_out"; then
    echo "✗ Regression C10 FAIL — the aged-out reservation adr-$id was not named as abandoned:" >&2
    printf '%s\n' "$old_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF -- "--release" <<<"$old_out"; then
    echo "✗ Regression C10 FAIL — an aged-out reservation was reported but no --release remedy was printed:" >&2
    printf '%s\n' "$old_out" | sed 's/^/    /' >&2
    return 1
  fi
  if grep -qE "adr-0099 \(reserved" <<<"$old_out"; then
    echo "✗ Regression C10 FAIL — the undated reservation adr-0099 was named abandoned even with a zero floor, though its age can't be read:" >&2
    printf '%s\n' "$old_out" | sed 's/^/    /' >&2
    return 1
  fi

  echo "✓ Regression C10 PASS — adr-$id was read as in-flight while young and abandoned once aged past the floor; adr-0099 stayed undated throughout, never abandoned"
}

# ---------------------------------------------------------------------------
# Regression C11 — reproduces the cross-branch reservation topology: a number that is free on
# origin/main AND free of any local claim, yet already reserved by a tag belonging to a DIFFERENT,
# unmerged, unpushed branch. adr-audit.sh and a plain README scan cannot see this — the reserving
# branch never reached the remote — so only adr-provenance.sh's own tag-namespace check can catch a
# session that hand-picks a "free-looking" number instead of running --create. Four sub-cases, all
# against the same throwaway origin:
#   1. setup            — feature/other-session runs --create for real (reserving the number and
#                          pushing its tag with branch=feature/other-session) and commits locally,
#                          but the branch itself is NEVER pushed: the number is now absent from
#                          origin/main, absent from every remote branch ref, and reserved by a tag
#                          attributed to a branch this checkout has never heard of.
#   2. negative (the point of the phase) — a second, unrelated branch hand-writes an ADR at that
#                          SAME number instead of allocating one, and adr-provenance.sh must refuse
#                          it, naming the number, the reservation, and the branch that owns it.
#   3. second negative   — a number with NO reservation at all (never run through --create in this
#                          throwaway origin) must fail with the other message, "never reserved", not
#                          "reserved by" — the two dies are for different mistakes and must not be
#                          conflated. Run against the same w2, on top of sub-case 2's commit.
#   4. positive control  — a THIRD branch that runs --create honestly must pass. Without this, a
#                          checker that fails every negative above by simply always failing would
#                          look identical to a correct one; only a passing positive rules that out.
# ---------------------------------------------------------------------------
regression_c11_hand_picked_onto_live_reservation() {
  echo "→ Regression C11 — a hand-picked number already reserved by another branch's tag is caught"
  local dir="$TMP/regressionC11"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  # --- 1. setup: the other session reserves a number for real, commits locally, and never pushes
  # the branch — so the number is invisible on every remote ref but a live tag reserves it ---
  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }
  git_q -C "$dir/w1" checkout --quiet -b feature/other-session

  if ! (cd "$dir/w1" && bash .claude/bin/adr-alloc.sh --create other-decision --title "Other decision") \
    >"$dir/create.log" 2>&1
  then
    echo "✗ Regression C11 FAIL — the other session's --create failed:" >&2
    cat "$dir/create.log" >&2
    return 1
  fi

  local id
  id="$(grep -oE '^→ allocated ADR [0-9][0-9][0-9][0-9]$' "$dir/create.log" | grep -oE '[0-9][0-9][0-9][0-9]$')"
  [[ -n "$id" ]] || { echo "✗ Regression C11 FAIL — could not parse the other session's allocated id:" >&2; cat "$dir/create.log" >&2; return 1; }

  git_q -C "$dir/w1" add -A
  git_q -C "$dir/w1" commit --quiet -m "add ADR $id"
  # Deliberately never pushed — the whole point is that this branch is invisible to a fresh clone.

  # --- 2. negative: a fresh, unrelated branch hand-picks that SAME number instead of allocating
  # its own — must be refused, naming the number, the reservation, and the true owner ---
  mk_clone "$dir/origin.git" "$dir/w2" || { echo "✗ mk_clone w2 failed" >&2; return 1; }
  cp "$PROV" "$dir/w2/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w2/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w2" checkout --quiet -b feature/hand-picked

  printf '%s' "$TEMPLATE_BODY" | sed "s/NNNN — Title/$id — Hand picked/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-03-01/" \
    >"$dir/w2/docs/decisions/${id}-hand-picked.md"
  cat >"$dir/w2/docs/decisions/README.md" <<EOF
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [$id](${id}-hand-picked.md) | Hand picked | Accepted | 2026-03-01 |

## Adding an ADR
EOF
  git_q -C "$dir/w2" add -A
  git_q -C "$dir/w2" commit --quiet -m "hand-pick ADR $id"

  local neg1_rc=0 neg1_out
  neg1_out="$(cd "$dir/w2" && bash .claude/bin/adr-provenance.sh 2>&1)" || neg1_rc=$?

  if ((neg1_rc == 0)); then
    echo "✗ Regression C11 FAIL — adr-provenance.sh exited 0 for a hand-picked number ($id) already reserved by feature/other-session:" >&2
    printf '%s\n' "$neg1_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-$id" <<<"$neg1_out"; then
    echo "✗ Regression C11 FAIL — the failure never named adr-$id:" >&2
    printf '%s\n' "$neg1_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "reserved by" <<<"$neg1_out"; then
    echo "✗ Regression C11 FAIL — the failure never said \"reserved by\":" >&2
    printf '%s\n' "$neg1_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "feature/other-session" <<<"$neg1_out"; then
    echo "✗ Regression C11 FAIL — the failure never named the true owner feature/other-session:" >&2
    printf '%s\n' "$neg1_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 3. second negative, same w2, on top of sub-case 2's commit: a number with no reservation at
  # all (never run through --create in this throwaway origin) must fail with "never reserved" ---
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0009 — Invented/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-03-01/' \
    >"$dir/w2/docs/decisions/0009-invented.md"
  cat >"$dir/w2/docs/decisions/README.md" <<EOF
# Architecture decision records

## Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0001](0001-seed-one.md) | Seed one | Accepted | 2026-01-01 |
| [0002](0002-seed-two.md) | Seed two | Accepted | 2026-01-01 |
| [$id](${id}-hand-picked.md) | Hand picked | Accepted | 2026-03-01 |
| [0009](0009-invented.md) | Invented | Accepted | 2026-03-01 |

## Adding an ADR
EOF
  git_q -C "$dir/w2" add -A
  git_q -C "$dir/w2" commit --quiet -m "invent ADR 0009"

  local neg2_rc=0 neg2_out
  neg2_out="$(cd "$dir/w2" && bash .claude/bin/adr-provenance.sh 2>&1)" || neg2_rc=$?

  if ((neg2_rc == 0)); then
    echo "✗ Regression C11 FAIL — adr-provenance.sh exited 0 for adr-0009, which was never reserved:" >&2
    printf '%s\n' "$neg2_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "never reserved" <<<"$neg2_out"; then
    echo "✗ Regression C11 FAIL — the failure never said \"never reserved\":" >&2
    printf '%s\n' "$neg2_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-0009" <<<"$neg2_out"; then
    echo "✗ Regression C11 FAIL — the failure never named adr-0009:" >&2
    printf '%s\n' "$neg2_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 4. positive control: a THIRD branch that runs --create honestly must pass — rules out a
  # checker that "catches" both negatives above by simply always failing ---
  mk_clone "$dir/origin.git" "$dir/w3" || { echo "✗ mk_clone w3 failed" >&2; return 1; }
  cp "$PROV" "$dir/w3/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w3/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w3" checkout --quiet -b feature/proper

  if ! (cd "$dir/w3" && bash .claude/bin/adr-alloc.sh --create proper-decision --title "Proper decision") \
    >"$dir/create-proper.log" 2>&1
  then
    echo "✗ Regression C11 FAIL — the positive control's --create failed:" >&2
    cat "$dir/create-proper.log" >&2
    return 1
  fi
  git_q -C "$dir/w3" add -A
  git_q -C "$dir/w3" commit --quiet -m "add proper ADR"

  local pos_rc=0 pos_out
  pos_out="$(cd "$dir/w3" && bash .claude/bin/adr-provenance.sh 2>&1)" || pos_rc=$?
  if ((pos_rc != 0)); then
    echo "✗ Regression C11 FAIL — adr-provenance.sh rejected a properly allocated branch:" >&2
    printf '%s\n' "$pos_out" | sed 's/^/    /' >&2
    return 1
  fi

  echo "✓ Regression C11 PASS — a hand-picked, elsewhere-reserved number and an unreserved number were both caught, and a properly allocated branch passed"
}

# ---------------------------------------------------------------------------
# Regression C12 — defects in adr-provenance.sh's own checker mechanics, not the
# branch-attribution topology C11 exercises: a sibling phase rather than a C11 extension, because
# these are defects in the CHECKER itself (rename detection, base-ref validation, file-source
# selection, lightweight-tag detection), independent of which branch a reservation is attributed
# to. Five sub-cases, against a single shared throwaway origin:
#   1. rename/rekey hole  — a branch that `git mv`s an ADR ALREADY on origin/main (the --rekey
#                          shape: repairing an already-landed collision) to a different, never-
#                          reserved number, and commits, must FAIL. This only reproduces the real
#                          bug when the "before" path exists in $BASE's own tree: a file created
#                          and renamed entirely within the branch's own new commits never appears
#                          as a rename in a two-tree diff against $BASE at all (the "before" path
#                          was never in $BASE's tree to pair against), so that shape would pass
#                          even with the bug present and prove nothing.
#   2. fail-closed base   — `--base` naming a ref this clone does not have must exit non-zero and
#                          must NOT print "✓ no new ADR numbers" — `git fetch origin main`
#                          succeeding is not proof `$BASE` itself resolves.
#   3. committed-only     — an untracked, unreserved docs/decisions/NNNN-*.md must not fail a
#                          `--committed-only` run (pre-push never sees an untracked file — it is
#                          not part of what the push carries), while the default run (which still
#                          includes staged + untracked) fails on the same file.
#   4. lightweight tag    — a reservation ref that is a lightweight tag, not annotated, must FAIL
#                          outright rather than merely warn: a recorded decision already established
#                          that a lightweight tag can silently no-op on a collision instead of
#                          rejecting it, so it is not a valid reservation at all.
#   5. unattributed tag   — an annotated reservation tag carrying no branch= field must FAIL, not
#                          merely warn: a tag with no branch= attributes its number to nobody, so a
#                          warning leaves the caller nothing to reconcile the number against.
# ---------------------------------------------------------------------------
regression_c12_provenance_checker_defects() {
  echo "→ Regression C12 — adr-provenance.sh's own checker defects (rename hole, base validation, file sources, lightweight tags, unattributed tags)"
  local dir="$TMP/regressionC12"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  # --- 1. rename/rekey hole: land a third ADR directly on origin/main (so the rename below spans
  # the merge-base boundary), then a fresh branch git-mv's it to an unreserved number and commits
  # ---
  mk_clone "$dir/origin.git" "$dir/seed2" || { echo "✗ mk_clone seed2 failed" >&2; return 1; }
  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0003 — Existing/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-01-02/' \
    >"$dir/seed2/docs/decisions/0003-existing.md"
  git_q -C "$dir/seed2" add -A
  git_q -C "$dir/seed2" commit --quiet -m "add ADR 0003 directly on main"
  git_q -C "$dir/seed2" push --quiet origin main

  mk_clone "$dir/origin.git" "$dir/w1" || { echo "✗ mk_clone w1 failed" >&2; return 1; }
  cp "$PROV" "$dir/w1/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w1/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w1" checkout --quiet -b feature/rename-hole

  local unreserved="0098"
  git_q -C "$dir/w1" mv docs/decisions/0003-existing.md "docs/decisions/${unreserved}-existing.md"
  git_q -C "$dir/w1" commit --quiet -m "rekey 0003 to $unreserved"

  local ren_rc=0 ren_out
  ren_out="$(cd "$dir/w1" && bash .claude/bin/adr-provenance.sh 2>&1)" || ren_rc=$?
  if ((ren_rc == 0)); then
    echo "✗ Regression C12 FAIL — adr-provenance.sh exited 0 after renaming ADR 0003 to an unreserved number ($unreserved) — the rename hole is back:" >&2
    printf '%s\n' "$ren_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-$unreserved" <<<"$ren_out"; then
    echo "✗ Regression C12 FAIL — the failure never named adr-$unreserved:" >&2
    printf '%s\n' "$ren_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 2. fail-closed base: a $BASE this clone cannot resolve must fail loudly, not print ✓ ---
  local base_rc=0 base_out
  base_out="$(cd "$dir/w1" && bash .claude/bin/adr-provenance.sh --base does-not-exist-ref 2>&1)" || base_rc=$?
  if ((base_rc == 0)); then
    echo "✗ Regression C12 FAIL — adr-provenance.sh --base does-not-exist-ref exited 0:" >&2
    printf '%s\n' "$base_out" | sed 's/^/    /' >&2
    return 1
  fi
  if grep -qF "✓" <<<"$base_out"; then
    echo "✗ Regression C12 FAIL — adr-provenance.sh --base does-not-exist-ref printed a ✓ line despite failing:" >&2
    printf '%s\n' "$base_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 3. --committed-only ignores an untracked stray; the default run still catches it ---
  mk_clone "$dir/origin.git" "$dir/w2" || { echo "✗ mk_clone w2 failed" >&2; return 1; }
  cp "$PROV" "$dir/w2/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w2/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w2" checkout --quiet -b feature/stray-untracked

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0097 — Stray/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-03-01/' \
    >"$dir/w2/docs/decisions/0097-stray.md"
  # Deliberately never `git add`ed — pre-push never sees this file, so --committed-only must not
  # either.

  local co_rc=0 co_out
  co_out="$(cd "$dir/w2" && bash .claude/bin/adr-provenance.sh --committed-only 2>&1)" || co_rc=$?
  if ((co_rc != 0)); then
    echo "✗ Regression C12 FAIL — --committed-only failed on an untracked stray it should ignore:" >&2
    printf '%s\n' "$co_out" | sed 's/^/    /' >&2
    return 1
  fi

  local def_rc=0 def_out
  def_out="$(cd "$dir/w2" && bash .claude/bin/adr-provenance.sh 2>&1)" || def_rc=$?
  if ((def_rc == 0)); then
    echo "✗ Regression C12 FAIL — the default run passed despite the untracked, unreserved stray adr-0097:" >&2
    printf '%s\n' "$def_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 4. a lightweight (non-annotated) reservation tag must FAIL, not warn ---
  mk_clone "$dir/origin.git" "$dir/w3" || { echo "✗ mk_clone w3 failed" >&2; return 1; }
  cp "$PROV" "$dir/w3/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w3/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w3" checkout --quiet -b feature/lightweight-tag

  local light_sha
  light_sha="$(git_q -C "$dir/w3" rev-parse HEAD)"
  git_q -C "$dir/w3" tag light-tmp "$light_sha"
  git_q -C "$dir/w3" push --quiet --no-verify origin refs/tags/light-tmp:refs/tags/adr-0096
  git_q -C "$dir/w3" tag -d light-tmp >/dev/null

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0096 — Lightweight/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-03-01/' \
    >"$dir/w3/docs/decisions/0096-lightweight.md"
  git_q -C "$dir/w3" add -A
  git_q -C "$dir/w3" commit --quiet -m "add ADR 0096 against a lightweight reservation"

  local light_rc=0 light_out
  light_out="$(cd "$dir/w3" && bash .claude/bin/adr-provenance.sh 2>&1)" || light_rc=$?
  if ((light_rc == 0)); then
    echo "✗ Regression C12 FAIL — adr-provenance.sh exited 0 against a lightweight (non-annotated) reservation tag:" >&2
    printf '%s\n' "$light_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "lightweight" <<<"$light_out"; then
    echo "✗ Regression C12 FAIL — the failure never said \"lightweight\":" >&2
    printf '%s\n' "$light_out" | sed 's/^/    /' >&2
    return 1
  fi

  # --- 5. an annotated but unattributed (no branch=) reservation tag must FAIL, not warn ---
  mk_clone "$dir/origin.git" "$dir/w4" || { echo "✗ mk_clone w4 failed" >&2; return 1; }
  cp "$PROV" "$dir/w4/.claude/bin/adr-provenance.sh"
  chmod +x "$dir/w4/.claude/bin/adr-provenance.sh"
  git_q -C "$dir/w4" checkout --quiet -b feature/unattributed-tag

  local unattr_sha
  unattr_sha="$(git_q -C "$dir/w4" rev-parse HEAD)"
  git_q -C "$dir/w4" tag -a -m "adr-alloc reservation pid=$$ $(date +%s.%N 2>/dev/null || date +%s)" unattr-tmp "$unattr_sha"
  git_q -C "$dir/w4" push --quiet --no-verify origin refs/tags/unattr-tmp:refs/tags/adr-0095
  git_q -C "$dir/w4" tag -d unattr-tmp >/dev/null

  printf '%s' "$TEMPLATE_BODY" | sed 's/NNNN — Title/0095 — Unattributed/; s/Proposed | Accepted.*/Accepted/; s/YYYY-MM-DD/2026-03-01/' \
    >"$dir/w4/docs/decisions/0095-unattributed.md"
  git_q -C "$dir/w4" add -A
  git_q -C "$dir/w4" commit --quiet -m "add ADR 0095 against an unattributed reservation"

  local unattr_rc=0 unattr_out
  unattr_out="$(cd "$dir/w4" && bash .claude/bin/adr-provenance.sh 2>&1)" || unattr_rc=$?
  if ((unattr_rc == 0)); then
    echo "✗ Regression C12 FAIL — adr-provenance.sh exited 0 against an annotated reservation tag with no branch= field:" >&2
    printf '%s\n' "$unattr_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "adr-0095" <<<"$unattr_out"; then
    echo "✗ Regression C12 FAIL — the failure never named adr-0095:" >&2
    printf '%s\n' "$unattr_out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! grep -qF "unattributable" <<<"$unattr_out"; then
    echo "✗ Regression C12 FAIL — the failure never said \"unattributable\":" >&2
    printf '%s\n' "$unattr_out" | sed 's/^/    /' >&2
    return 1
  fi

  echo "✓ Regression C12 PASS — rename hole caught, an unresolvable --base fails closed, --committed-only ignores an untracked stray, a lightweight reservation tag fails, and an unattributed annotated tag fails"
}

# Each phase_x / regression_x is called as `|| overall=1`, which disables `set -e` for the entire
# call subtree (this script's own, not the racers' — each racer subshell still runs with its own
# `set -euo pipefail` from adr-alloc.sh). A failing command inside one does not abort the script;
# each function's own explicit `return 1` checks are what actually catch a failure.
overall=0

phase_a || overall=1
echo
phase_b || overall=1
echo
regression_c1_live_reservation_not_abandoned || overall=1
echo
regression_c2_insert_row_at_eof || overall=1
echo
regression_c3_create_writes_file_and_row || overall=1
echo
regression_c4_cross_branch_duplicate_number || overall=1
echo
regression_c5_rekey_duplicate || overall=1
echo
regression_c6_rekey_unresolvable || overall=1
echo
regression_c7_rekey_unambiguous || overall=1
echo
regression_c8_rekey_row_at_eof || overall=1
echo
regression_c9_find_index_row_ambiguous || overall=1
echo
regression_c10_in_flight_reservation_not_abandoned || overall=1
echo
regression_c11_hand_picked_onto_live_reservation || overall=1
echo
regression_c12_provenance_checker_defects || overall=1

echo
if ((overall)); then
  echo "✗ FAIL — one or more phases/checks failed, see above" >&2
else
  echo "✓ PASS — both concurrency phases and all regression checks green"
fi
exit "$overall"
