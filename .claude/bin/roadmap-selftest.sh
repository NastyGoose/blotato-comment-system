#!/usr/bin/env bash
#
# roadmap-selftest.sh — prove roadmap task-id allocation is collision-free under concurrency.
#
#   roadmap-selftest.sh [N]     # N concurrent racers per phase, default 8
#
# Builds throwaway bare "origin"s and clones under mktemp -d and races concurrent
# `roadmap-status.sh --create` calls at them. It never touches this repo's working tree and
# never talks to the real origin. Nine phases, each proving a different topology real sessions
# hit:
#
#   Phase A — independent clones. N racers, N separate clones. Every push contest is resolved
#             by the remote's push rejection; the id each racer holds is always genuinely taken
#             by the time it loses, so this never exercises the "rejected but my id is still
#             free" branch.
#   Phase B — shared tree. N concurrent --create calls in a SINGLE clone — the topology the
#             single-writer rule actually runs in, and the one the intra-checkout lock guards.
#   Phase C — mixed traffic. Creates racing against concurrent status flips of pre-seeded tasks
#             in other clones, so some pushes get rejected for reasons that have nothing to do
#             with id contention — the branch Phase A structurally cannot reach.
#   Phase D — stale lock. A shared clone with .claude/local/roadmap-alloc.lock pre-seeded with a
#             dead pid before any racer starts, so every racer's first acquire_lock call must
#             reclaim it — the one topology A/B/C never hit, since a freshly cloned checkout
#             never starts with a lock file at all.
#   Phase E — create racing a status flip, in ONE clone deliberately one commit behind
#             origin/main. B is creates-only in a shared tree, and C puts its flips in separate
#             clones, so neither ever has a --create and a status flip share a lock file AND a
#             working tree at once; starting behind forces the first sync_with_origin to rebase
#             for real instead of no-op.
#   Phase F — real hooks installed. Every phase above disables git hooks entirely
#             (`core.hooksPath=/dev/null`) to isolate the lock from every other reason a commit
#             can fail; this one instead copies the repo's own lefthook.yml into a single shared
#             clone and installs it for real, so the writer commits through the actual pre-commit
#             `roadmap-audit.sh --tracked-only` job — the exact wiring this phase exists to cover. A
#             hand-written `.git/hooks/pre-commit` was rejected: it would hardcode today's
#             invocation, so a future edit to lefthook.yml's `run:` line would drift silently past
#             this suite instead of being exercised by it. Neutralising pre-push had three options:
#             delete `.git/hooks/pre-push` (does not stick — lefthook recreates it on its next
#             config-checksum resync); exclude the pre-push jobs by name via LEFTHOOK_EXCLUDE
#             (breaks silently the moment a pre-push job is added to lefthook.yml without updating
#             that list, and the job that then fires makes Phase F misreport the allocator as
#             broken); or install ONLY the pre-commit hook, so pre-push cannot exist in the clone
#             at all — chosen: `lefthook install -f -r pre-commit` writes just
#             `.git/hooks/pre-commit`, and a later `git commit`'s auto-resync does not recreate
#             `.git/hooks/pre-push`. LEFTHOOK_EXCLUDE is kept anyway as a backstop for a future
#             lefthook version that resyncs the full hook set regardless (see hook_env). One more
#             consequence of real hooks: every pre-commit job in lefthook.yml now runs inside the
#             throwaway clone, not just roadmap-audit — `biome` is inert today only because roadmap
#             commits are pathspec-scoped to `.md` and its glob excludes them, which nothing here
#             asserts, so a future pre-commit job matching those paths would run `pnpm exec` in a
#             manifest-less repo and fail Phase F looking like a lock defect instead of a hook one.
#             Phase F also proves it has teeth: it ends by re-running a --create against a
#             deliberately un-narrowed audit (the regression it guards) and requires that call to
#             fail, so the phase can't go quietly green if it ever loses its ability to see it.
#   Phase G — stranded local flip. A single clone flips a status with --no-push (so the commit
#             lands locally but origin never sees it), then re-runs the SAME flip bare in the same
#             clone and requires that second run to actually publish it — the regression this guards:
#             before the fix, hitting the "already applied" branch with an unpushed local commit
#             just printed "nothing to do" and exited, stranding the flip forever.
#   Phase H — genuinely already-published flip. A bare re-run, --dry-run, and --no-push against a
#             flip that already reached origin must all stay a no-op, including once local main
#             carries an UNRELATED commit that has nothing to do with this flip — the topology
#             that actually distinguishes the fixed origin_field predicate from the old buggy
#             `git merge-base --is-ancestor HEAD origin/main` one, which would misread that
#             unrelated-ahead state as "not yet published" and re-push it.
#   Phase I — working tree stamped, commit never happened. Simulates a rejected pre-commit hook:
#             the task file reads back as the target status, but HEAD never moved. A bare re-run
#             must commit the pending change before republishing — the blocker variant of that same
#             regression, where calling push_status_commit directly against an unmoved HEAD makes
#             git report "Everything up-to-date" and the script claims success while origin keeps
#             the old status.
#
# Three failure modes, and telling them apart is the whole point:
#   COLLISION    — two racers landed the SAME id, or the lock witness (ROADMAP_LOCK_WITNESS, only
#                  wired into the phases that share one lock file) recorded two holders present
#                  at once. The invariant is broken; this must never fire.
#   retry cap    — a racer gave up after exhausting its attempts. Nothing collided and nothing
#                  was lost, so this bounds throughput, not correctness.
#   silent death — a racer exited non-zero with no "✗ "-prefixed message. A bare failure with no
#                  explanation is the exact signature of a `set -e` abort mid-script.
# N is a throughput dial, not a correctness one: every racer contends for the same next-free id, so
# raising N raises contention, and past some point — machine-dependent, since it turns on core count
# and how fast the throwaway origin's disk is — racers start exhausting the retry cap. That bound is
# the expected shape, not a regression: no value of N may ever make two racers land the SAME id.
# Pick a value that fits the machine, and read a shortfall as the retry cap unless the collision or
# silent-death verdicts say otherwise.
set -euo pipefail

N="${1:-8}"
if ! [[ "$N" =~ ^[0-9]+$ ]] || ((N < 2)); then
  echo "usage: roadmap-selftest.sh [N]   (N >= 2, default 8)" >&2
  exit 1
fi

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WRITER="$PRIMARY/.claude/bin/roadmap-status.sh"
[[ -f "$WRITER" ]] || { echo "✗ no roadmap-status.sh next to this script" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Isolate from the developer's own git identity/hooks; these repos are disposable.
git_q() { git -c user.name=selftest -c user.email=selftest@invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

# Writes a minimal task file. write_task <path> <id> <status> <title>
write_task() {
  cat >"$1" <<EOF
---
id: $2
title: $4
status: $3
priority: low
depends_on: []
parent: null
origin: seed
created: 2026-01-01
updated: 2026-01-01
---

## Goal
$4.
EOF
}

# Builds a throwaway bare origin plus a seed clone carrying a single TASK-1 task, pushed.
# mk_origin <phase-dir>
mk_origin() {
  local dir="$1"
  git_q init --quiet --bare -b main "$dir/origin.git"
  git_q init --quiet -b main "$dir/seed"
  mkdir -p "$dir/seed/roadmap/tasks" "$dir/seed/.claude/bin" "$dir/seed/.claude/local"
  cp "$WRITER" "$dir/seed/.claude/bin/roadmap-status.sh"
  chmod +x "$dir/seed/.claude/bin/roadmap-status.sh"
  echo '{}' >"$dir/seed/.claude/local/port-registry.json"
  write_task "$dir/seed/roadmap/tasks/TASK-1-seed.md" TASK-1 "done" "seed task"
  git_q -C "$dir/seed" add -A
  git_q -C "$dir/seed" commit --quiet -m seed
  git_q -C "$dir/seed" remote add origin "$dir/origin.git"
  git_q -C "$dir/seed" push --quiet origin main
}

# Clones <origin.git> into <dest> with the identity the writer needs.
mk_clone() {
  local origin="$1" dest="$2"
  git_q clone --quiet "$origin" "$dest"
  git -C "$dest" config user.name selftest
  git -C "$dest" config user.email selftest@invalid
  git -C "$dest" config commit.gpgsign false
  git -C "$dest" config core.hooksPath /dev/null
}

# Resolves the lefthook binary and config Phase F installs for real, from THIS checkout (not the
# clone) since a throwaway clone never runs `pnpm install` itself. Hard-fails rather than skipping
# when either is missing, matching the shlock/shellcheck precedent set by the relevant ADRs: a hook
# phase that quietly no-ops on a missing dependency would go green while testing nothing.
# resolve_lefthook
resolve_lefthook() {
  LEFTHOOK_BIN="$PRIMARY/node_modules/.bin/lefthook"
  if [[ ! -x "$LEFTHOOK_BIN" ]]; then
    echo "✗ no lefthook binary at $LEFTHOOK_BIN — run pnpm install" >&2
    return 1
  fi
  if [[ ! -f "$PRIMARY/lefthook.yml" ]]; then
    echo "✗ no lefthook.yml at $PRIMARY/lefthook.yml — this is a tracked repo file, so its absence means a broken or partial checkout, not a missing pnpm install" >&2
    return 1
  fi
  return 0
}

# Installs the repo's REAL pre-commit hook into <clone>, in an order that matters: the config is
# copied in before `lefthook install -f -r pre-commit` runs because lefthook re-syncs hooks
# whenever the config checksum changes, and a re-sync firing mid-race would have every racer in the
# shared clone rewriting .git/hooks/* concurrently. install_hooks <clone-dir>
install_hooks() {
  local clone="$1"
  cp "$PRIMARY/.claude/bin/roadmap-audit.sh" "$clone/.claude/bin/roadmap-audit.sh" ||
    { echo "✗ install_hooks: copying roadmap-audit.sh into $clone failed" >&2; return 1; }
  chmod +x "$clone/.claude/bin/roadmap-audit.sh"
  cp "$PRIMARY/lefthook.yml" "$clone/lefthook.yml" ||
    { echo "✗ install_hooks: copying lefthook.yml into $clone failed" >&2; return 1; }
  # `-r` also unsets core.hooksPath, so mk_clone's core.hooksPath=/dev/null override (needed for
  # every other phase) is undone as a side effect here rather than by a separate `git config
  # --unset`. `install -f -r pre-commit` writes ONLY .git/hooks/pre-commit — a subsequent `git
  # commit`'s auto-resync does not recreate .git/hooks/pre-push — so pre-push cannot exist in this
  # clone at all, which is what actually neutralises it; see hook_env for why LEFTHOOK_EXCLUDE is
  # still kept as a backstop on top of this.
  ( cd "$clone" && "$LEFTHOOK_BIN" install -f -r pre-commit ) ||
    { echo "✗ install_hooks: lefthook install -f -r pre-commit failed in $clone" >&2; return 1; }
  return 0
}

# Exports the env every racer/flipper subshell must carry once hooks are real. LEFTHOOK_BIN pins
# the resolved binary so the generated hook doesn't have to re-discover it. install_hooks now
# installs ONLY the pre-commit hook (`-r pre-commit`), so pre-push cannot exist in the clone at
# all; LEFTHOOK_EXCLUDE is kept anyway as a backstop, not the primary defense, in case a future
# lefthook version resyncs the full hook set regardless of which hooks were named at install time
# — a pre-push job failing there would land inside roadmap-status.sh's own push retry loop and get
# read as a lost race, buried under its 16 retries instead of surfacing as a hook failure:
# `typecheck` needs a package.json no throwaway clone has, `shellcheck` lints files this suite never
# touches, and `roadmap-selftest` at pre-push would recurse into this very suite (making that job
# safe to run against a bare repo is separate work). NO_COLOR is set for a readable dumped log, but
# it is best-effort only: lefthook's banner keeps ANSI escapes on some of its lines regardless, so
# nothing downstream may assume these logs are plain text. That is why assert_hook_ran keys on the
# audit's own stdout line rather than on anything lefthook prints around it. hook_env
hook_env() {
  export LEFTHOOK_BIN
  export LEFTHOOK_EXCLUDE="typecheck,shellcheck,roadmap-selftest"
  export NO_COLOR=1
}

# Fails unless every given log shows lefthook's roadmap-audit job actually EXECUTED, not merely
# that its name appears — lefthook prints "roadmap-audit (skip) <reason>" for a job it skips, and
# that line matches a bare `grep -q 'roadmap-audit'` just as well as a real run does. A name-only
# check therefore reports PASS for a phase in which the job never fired at all — excluding it by
# name, or narrowing its glob, would go completely unnoticed: the same defect one level up, inside
# the function whose whole job is to prevent it. Keyed instead on the audit's OWN stdout signature,
# "roadmap audit clean", which only `roadmap-audit.sh` itself prints, and only when it actually ran
# to completion; assert_hook_ran is only reached after assert_phase has already passed, i.e. every
# commit in the log succeeded, so a passing audit is the only outcome a real run can have produced.
# The skip line is checked for explicitly too, so a future `glob:`/`skip:` change to the job, or a
# typo in LEFTHOOK_EXCLUDE that widens it, fails loud instead of silently matching the old grep.
# assert_hook_ran <log>...
assert_hook_ran() {
  local ok=0 log
  for log in "$@"; do
    if grep -q 'roadmap-audit (skip)' "$log"; then
      echo "✗ hook skipped, not run — $log shows roadmap-audit (skip); check LEFTHOOK_EXCLUDE and the job's glob/skip condition" >&2
      sed 's/^/    /' "$log" >&2
      ok=1
    elif ! grep -q 'roadmap audit clean' "$log"; then
      echo "✗ hook never ran — $log has no \"roadmap audit clean\" line; lefthook may not be installed" >&2
      sed 's/^/    /' "$log" >&2
      ok=1
    fi
  done
  return "$ok"
}

# Fetches origin/main from $1 (a seed clone), extracts the TASK-ids landed by roadmap/tasks/TASK-*-
# racer-<n>.md, prints the summary table, and reports collisions.
# Sets LANDED_N / UNIQUE_N / LANDED_INDICES (the racer numbers, e.g. "1 3 4", that landed under
# ANY id — a re-key changes a racer's id but never its "-racer-<n>" slug, so this still finds it).
# report_landed <seed-dir> <expected-n>
report_landed() {
  local seed="$1" expected="$2" files
  git_q -C "$seed" fetch --quiet origin main
  files="$(git -C "$seed" ls-tree -r --name-only origin/main -- roadmap/tasks |
    grep -E '^roadmap/tasks/TASK-[0-9]+-racer-[0-9]+\.md$' || true)"
  LANDED="$(printf '%s\n' "$files" | sed -n 's|^roadmap/tasks/\(TASK-[0-9][0-9]*\)-racer-[0-9][0-9]*\.md$|\1|p' | sort)"
  LANDED_N="$(printf '%s\n' "$LANDED" | grep -c '^TASK-' || true)"
  UNIQUE_N="$(printf '%s\n' "$LANDED" | sort -u | grep -c '^TASK-' || true)"
  LANDED_INDICES="$(printf '%s\n' "$files" | sed -n 's|^roadmap/tasks/TASK-[0-9]\{1,\}-racer-\([0-9]\{1,\}\)\.md$|\1|p' | sort -n | tr '\n' ' ')"
  echo "  racers      : $expected"
  echo "  files landed: $LANDED_N"
  echo "  unique ids  : $UNIQUE_N"
  printf '  ids         : %s\n' "$(printf '%s' "$LANDED" | tr '\n' ' ')"
  if ((UNIQUE_N != LANDED_N)); then
    echo "✗ COLLISION — $LANDED_N files landed but only $UNIQUE_N distinct ids:" >&2
    printf '%s\n' "$LANDED" | uniq -d | sed 's/^/    /' >&2
    return 1
  fi
  return 0
}

# A racer that never landed, one line per racer naming its OWN last "✗ "-prefixed reason instead
# of assuming every shortfall is the retry cap: a racer that died on the rebase path, or had its
# file clobbered, is a different failure than one that legitimately exhausted its push attempts,
# and only the racer's own log can tell them apart.
# report_retry_cap <expected-n> <log-dir> <log-prefix> [<marker>], reading LANDED_INDICES from
# report_landed. <marker> defaults to the fatal "✗ "; a call on a phase's informational,
# still-passing branch must pass a non-"✗ " marker (e.g. "!") instead — assert_no_silent_death
# greps logs for "^✗ ", so a "✗ "-prefixed line from a phase that goes on to pass would make a
# grep-based gate over this script's own output misread a green run as failed.
report_retry_cap() {
  local expected="$1" dir="$2" prefix="$3" marker="${4:-✗}" missing=0 i reason
  for ((i = 1; i <= expected; i++)); do
    if [[ " $LANDED_INDICES " != *" $i "* ]]; then
      missing=$((missing + 1))
      reason="$(grep '^✗ ' "$dir/$prefix-$i.log" 2>/dev/null | tail -1 || true)"
      echo "$marker $prefix $i did not land — ${reason:-no ✗-prefixed message found in its log}" >&2
    fi
  done
  echo "$marker $missing/$expected racer(s) did not land" >&2
}

# Fails if any (log, exit-code) pair shows a non-zero exit with no "✗ "-prefixed message anywhere
# in its log — the exact signature of a `set -e` abort with no diagnostic.
# Consumes pairs: assert_no_silent_death <log1> <rc1> [<log2> <rc2> ...]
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

dump_logs() {
  local dir="$1" prefix="$2" n="$3" i=1
  while ((i <= n)); do
    echo "--- $prefix $i ---" >&2
    cat "$dir/$prefix-$i.log" >&2
    i=$((i + 1))
  done
}

# Fails if any flipper (log, exit-code) pair shows a non-zero exit for any reason OTHER than
# exhausting its own push retry cap: a flip sharing an origin with N concurrent --create racers
# can legitimately lose that push race repeatedly and give up (a throughput bound, same as a
# racer's), but anything else — a false rebase conflict, a corrupted target, a silent death — is
# the defect class this suite exists to catch, and a status flip that dies for THAT reason must
# not be waved through as "nothing to see here."
# assert_flippers_succeeded <log1> <rc1> [<log2> <rc2> ...]
assert_flippers_succeeded() {
  local ok=0 log rc reason
  while (($#)); do
    log="$1"
    rc="$2"
    shift 2
    if ((rc != 0)); then
      reason="$(grep '^✗ ' "$log" | tail -1 || true)"
      if [[ "$reason" == *"push kept losing the race"* ]]; then
        echo "  ! flipper exhausted its own retry cap under combined churn — $log: $reason" >&2
      else
        echo "✗ flipper failed — $log exited $rc: ${reason:-no ✗-prefixed message found}" >&2
        sed 's/^/    /' "$log" >&2
        ok=1
      fi
    fi
  done
  return "$ok"
}

# Fails if ROADMAP_LOCK_WITNESS ever recorded two holders present at once (roadmap-status.sh's
# witness_enter/witness_exit append/remove this process's pid around the lock it believes it
# holds). Only meaningful for phases where every racer shares one lock file in one clone.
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

# Backgrounds $2 --create racers, each reading roadmap/tasks/NEW-racer-<i>.md, and waits for all
# of them. $4.. names one clone directory per racer, or a single shared one repeated for every
# racer (the shared-tree topology B, D and E all race in). Sets RACER_LOGS / RACER_RCS (parallel
# arrays) for the caller to assert against; $3, if non-empty, is forwarded into each racer's
# environment as ROADMAP_LOCK_WITNESS.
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
        ROADMAP_LOCK_WITNESS="$witness" bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-racer-$i.md"
      else
        bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-racer-$i.md"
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

# The shared verdict tail for phases A, B, D and E once their racers (and, for E, its flippers)
# have all landed or died: report_landed, then the witness check FIRST — a real loss of mutual
# exclusion is the most serious of the three failure modes this suite tells apart, and checking
# silent-death first (as this used to) meant a mutant always-granting lock printed only "silent
# death" lines and never surfaced the witness verdict, even with violations on record. Then
# silent-death, then the landed-count floor. <pass-msg> may contain a literal "$UNIQUE_N" (escape
# the "$" so it survives the call unexpanded) to have it interpolated once report_landed has set
# it. Consumes pairs: assert_phase <seed-dir> <n> <log-dir> <witness-or-empty> <pass-msg> <log1>
# <rc1> [<log2> <rc2> ...]
assert_phase() {
  local seed="$1" n="$2" dir="$3" witness="$4" pass_msg="$5"
  shift 5

  echo
  if ! report_landed "$seed" "$n"; then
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
# Phase A — independent clones. Every push contest is resolved by the remote rejecting a
# genuine same-id collision, since every racer starts from identical state and contends for the
# same id.
# ---------------------------------------------------------------------------
phase_a() {
  echo "→ Phase A — independent clones ($N racers, $N clones)"
  local dir="$TMP/phaseA"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  local i=1 clone_dirs=()
  while ((i <= N)); do
    mk_clone "$dir/origin.git" "$dir/w$i" || { echo "✗ mk_clone w$i failed" >&2; return 1; }
    write_task "$dir/w$i/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    clone_dirs+=("$dir/w$i")
    i=$((i + 1))
  done

  run_racers "$dir" "$N" "" "${clone_dirs[@]}"

  local pairs=() j=0
  while ((j < N)); do
    pairs+=("${RACER_LOGS[$j]}" "${RACER_RCS[$j]}")
    j=$((j + 1))
  done
  assert_phase "$dir/seed" "$N" "$dir" "" \
    "Phase A PASS — $N concurrent allocations, \$UNIQUE_N distinct ids, no collision" \
    "${pairs[@]}"
}

# ---------------------------------------------------------------------------
# Phase B — shared tree. N concurrent --create calls in ONE clone: the topology the
# single-writer rule actually runs sessions in, and the one the intra-checkout allocation lock
# is there to serialize.
# ---------------------------------------------------------------------------
phase_b() {
  echo "→ Phase B — shared tree ($N concurrent --create calls in one clone)"
  local dir="$TMP/phaseB"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  local i=1
  while ((i <= N)); do
    write_task "$dir/shared/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    i=$((i + 1))
  done

  local witness="$dir/witness"
  run_racers "$dir" "$N" "$witness" "$dir/shared"

  local pairs=() j=0
  while ((j < N)); do
    pairs+=("${RACER_LOGS[$j]}" "${RACER_RCS[$j]}")
    j=$((j + 1))
  done
  assert_phase "$dir/seed" "$N" "$dir" "$witness" \
    "Phase B PASS — $N concurrent allocations in one clone, \$UNIQUE_N distinct ids, no collision, no witness overlap" \
    "${pairs[@]}"
}

# ---------------------------------------------------------------------------
# Phase C — mixed traffic. --create racers land alongside concurrent status flips of pre-seeded
# tasks, each in its own clone, so some of the racers' pushes are rejected for reasons that have
# nothing to do with id contention — the "rejected but my id is still free" branch Phase A can't
# reach, because every racer there starts identical and only ever contends for the SAME id.
# ---------------------------------------------------------------------------
phase_c() {
  local F=3
  echo "→ Phase C — mixed traffic ($N create racers, $F concurrent status flips elsewhere)"
  local dir="$TMP/phaseC"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  local k flip_id
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    write_task "$dir/seed/roadmap/tasks/${flip_id}-flip-target-$k.md" "$flip_id" backlog "flip target $k"
  done
  git_q -C "$dir/seed" add -A || { echo "✗ seeding flip targets: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed flip targets" ||
    { echo "✗ seeding flip targets: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding flip targets: push failed — flip targets never landed" >&2; return 1; }

  local i=1
  while ((i <= N)); do
    mk_clone "$dir/origin.git" "$dir/racer$i" || { echo "✗ mk_clone racer$i failed" >&2; return 1; }
    write_task "$dir/racer$i/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    i=$((i + 1))
  done
  for ((k = 1; k <= F; k++)); do
    mk_clone "$dir/origin.git" "$dir/flip$k" || { echo "✗ mk_clone flip$k failed" >&2; return 1; }
  done

  local pids=() logs=()
  i=1
  while ((i <= N)); do
    (
      cd "$dir/racer$i"
      bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-racer-$i.md"
    ) >"$dir/racer-$i.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/racer-$i.log")
    i=$((i + 1))
  done
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    (
      cd "$dir/flip$k"
      bash .claude/bin/roadmap-status.sh "$flip_id" in-dev
    ) >"$dir/flip-$k.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/flip-$k.log")
  done

  local rcs=() pid rc
  for pid in "${pids[@]}"; do
    rc=0
    wait "$pid" || rc=$?
    rcs+=("$rc")
  done

  echo
  if ! report_landed "$dir/seed" "$N"; then
    dump_logs "$dir" racer "$N"
    return 1
  fi

  local pairs=() j=0
  while ((j < ${#logs[@]})); do
    pairs+=("${logs[$j]}" "${rcs[$j]}")
    j=$((j + 1))
  done
  if ! assert_no_silent_death "${pairs[@]}"; then
    dump_logs "$dir" racer "$N"
    echo "--- flippers ---" >&2
    for ((k = 1; k <= F; k++)); do
      echo "--- flip $k ---" >&2
      cat "$dir/flip-$k.log" >&2
    done
    return 1
  fi

  local flip_pairs=()
  for ((k = 1; k <= F; k++)); do
    flip_pairs+=("$dir/flip-$k.log" "${rcs[$((N + k - 1))]}")
  done
  if ! assert_flippers_succeeded "${flip_pairs[@]}"; then
    return 1
  fi

  # Unlike Phase A/B, a retry-cap exhaustion here is NOT asserted against a fixed count: mixed
  # traffic adds extra churn on top of Phase A's own id contention, so losing some racers to the
  # retry cap bounds throughput under a harder workload rather than signaling a bug — same as
  # Phase A does at higher N. The floor is proportional (a quarter of N), not the flat "2" that
  # let N=2 pass with nothing landed and N=3 pass with one of three: at least 3 of 4 must land
  # regardless of N, which also means at least one always has to.
  if ((LANDED_N != N)); then
    local missing=$((N - LANDED_N)) max_missing=$((N / 4))
    echo
    if ((missing > max_missing)); then
      echo "✗ $missing/$N racers failed to land — more than the proportional retry-cap floor ($max_missing) allows; something else is wrong" >&2
      report_retry_cap "$N" "$dir" racer
      dump_logs "$dir" racer "$N"
      return 1
    fi
    echo "  ! $missing racer(s) exhausted the retry cap under combined create+flip churn — no collision, informational only" >&2
    report_retry_cap "$N" "$dir" racer "!"
  fi

  echo
  echo "✓ Phase C PASS — $N create racers survived $F concurrent unrelated status flips, $UNIQUE_N distinct ids, no collision, no silent death, all flips succeeded"
  return 0
}

# ---------------------------------------------------------------------------
# Phase D — stale lock. A single shared clone with .claude/local/roadmap-alloc.lock pre-seeded
# with a dead pid before any racer starts, so every racer's first acquire_lock call must reclaim
# it instead of finding no lock file at all — the one path A/B/C never exercise.
# ---------------------------------------------------------------------------
phase_d() {
  echo "→ Phase D — stale lock ($N concurrent --create calls, one pre-seeded dead-pid lock)"
  local dir="$TMP/phaseD"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }
  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  mkdir -p "$dir/shared/.claude/local"
  # A pid nothing on this machine can hold: every racer's first acquire_lock call must reclaim
  # this. Guaranteed free rather than just probably free — macOS caps real pids below 100000
  # (PID_MAX_DEFAULT 99999), so 999999 can never be a live process here.
  printf '999999\n' >"$dir/shared/.claude/local/roadmap-alloc.lock"

  local i=1
  while ((i <= N)); do
    write_task "$dir/shared/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    i=$((i + 1))
  done

  local witness="$dir/witness"
  run_racers "$dir" "$N" "$witness" "$dir/shared"

  local pairs=() j=0
  while ((j < N)); do
    pairs+=("${RACER_LOGS[$j]}" "${RACER_RCS[$j]}")
    j=$((j + 1))
  done
  assert_phase "$dir/seed" "$N" "$dir" "$witness" \
    "Phase D PASS — $N concurrent allocations reclaimed a pre-seeded stale lock, \$UNIQUE_N distinct ids, no collision, no witness overlap" \
    "${pairs[@]}"
}

# ---------------------------------------------------------------------------
# Phase E — create racing a status flip, in ONE clone, deliberately one commit behind
# origin/main. Phase B is creates-only in a shared tree; Phase C's flips run in separate clones,
# so neither ever puts a --create and a status flip in the same lock file AND the same working
# tree at once. Starting the clone behind forces the first sync_with_origin here to actually
# rebase instead of no-op — the path that matters, since a status flip stamps its file before it
# takes the lock: if that stamp lands while someone else in this same tree is mid-rebase, the
# rebase can hit that dirty file and die reporting a conflict that never happened.
# ---------------------------------------------------------------------------
phase_e() {
  local F=3
  echo "→ Phase E — create racing a status flip in one behind-origin clone ($N create racers, $F status flips)"
  local dir="$TMP/phaseE"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  local k flip_id
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    write_task "$dir/seed/roadmap/tasks/${flip_id}-flip-target-$k.md" "$flip_id" backlog "flip target $k"
  done
  git_q -C "$dir/seed" add -A || { echo "✗ seeding flip targets: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed flip targets" ||
    { echo "✗ seeding flip targets: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding flip targets: push failed — flip targets never landed" >&2; return 1; }

  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  # Advance origin/main by one more commit AFTER shared is cloned, so shared starts one commit
  # behind it — the first sync_with_origin call any racer makes has to rebase for real.
  echo advanced >"$dir/seed/.selftest-advance"
  git_q -C "$dir/seed" add -A || { echo "✗ advancing origin: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "advance origin one commit past shared" ||
    { echo "✗ advancing origin: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ advancing origin: push failed" >&2; return 1; }

  local i=1
  while ((i <= N)); do
    write_task "$dir/shared/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    i=$((i + 1))
  done

  local witness="$dir/witness"
  local pids=() logs=()
  i=1
  while ((i <= N)); do
    (
      cd "$dir/shared"
      ROADMAP_LOCK_WITNESS="$witness" bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-racer-$i.md"
    ) >"$dir/racer-$i.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/racer-$i.log")
    i=$((i + 1))
  done
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    (
      cd "$dir/shared"
      ROADMAP_LOCK_WITNESS="$witness" bash .claude/bin/roadmap-status.sh "$flip_id" in-dev
    ) >"$dir/flip-$k.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/flip-$k.log")
  done

  local rcs=() pid rc
  for pid in "${pids[@]}"; do
    rc=0
    wait "$pid" || rc=$?
    rcs+=("$rc")
  done

  local pairs=() j=0
  while ((j < ${#logs[@]})); do
    pairs+=("${logs[$j]}" "${rcs[$j]}")
    j=$((j + 1))
  done
  # Racer + flipper logs combined: assert_phase's own silent-death check has to see both, same as
  # it did before this was pulled out into the shared helper.
  if ! assert_phase "$dir/seed" "$N" "$dir" "$witness" \
    "Phase E PASS — $N create racers + $F status flips in one behind-origin clone, \$UNIQUE_N distinct ids, no collision, all flips succeeded, no witness overlap" \
    "${pairs[@]}"; then
    echo "--- flippers ---" >&2
    for ((k = 1; k <= F; k++)); do
      echo "--- flip $k ---" >&2
      cat "$dir/flip-$k.log" >&2
    done
    return 1
  fi

  # assert_flippers_succeeded still tolerates a flipper that only exhausted its own push retry
  # cap (see its own comment above) — but this is a single clone with no unrelated churn of its
  # own to cause that, so that tolerance is unreachable here in practice, and any flipper failure
  # below is the real defect this phase exists to catch.
  local flip_pairs=()
  for ((k = 1; k <= F; k++)); do
    flip_pairs+=("$dir/flip-$k.log" "${rcs[$((N + k - 1))]}")
  done
  assert_flippers_succeeded "${flip_pairs[@]}"
}

# Phase F passing only shows the real hook doesn't BREAK the writer, which is a weaker claim than
# this phase needs to make: a future edit that drops --tracked-only from lefthook.yml (the defect
# it guards) must turn this suite red, not pass it. Runs against a FRESH clone off Phase F's own
# origin, never the shared one racers just used, because this check is single-threaded and has no
# concurrency of its own to prove — reusing the shared clone would mix its already-committed
# history into a config mutation that has nothing to do with it. phase_f_teeth <phase-dir>
phase_f_teeth() {
  local dir="$1"
  local teeth="$dir/teeth"
  mk_clone "$dir/origin.git" "$teeth" || { echo "✗ phase_f_teeth: mk_clone teeth failed" >&2; return 1; }
  install_hooks "$teeth" || return 1

  # Un-narrows THIS CLONE's copied lefthook.yml only — never the repo's own — to reproduce the
  # un-narrowed-audit regression: without --tracked-only the audit flags every OTHER session's
  # untracked NEW-*.md, not just the one this commit is trying to land. Re-running `install -f` afterward
  # matters because lefthook only re-syncs its generated hook when the config checksum changes.
  sed -i.bak 's/roadmap-audit\.sh --tracked-only/roadmap-audit.sh/' "$teeth/lefthook.yml" ||
    { echo "✗ phase_f_teeth: sed of lefthook.yml failed" >&2; return 1; }
  rm -f "$teeth/lefthook.yml.bak"
  ( cd "$teeth" && "$LEFTHOOK_BIN" install -f ) ||
    { echo "✗ phase_f_teeth: lefthook install -f after sed failed" >&2; return 1; }

  # Stands in for another session's in-flight --create: left untracked, exactly like the file an
  # un-narrowed audit is supposed to trip over. A different, unrelated file is the one actually
  # committed here.
  write_task "$teeth/roadmap/tasks/NEW-peer-session.md" NEW backlog "peer session"
  write_task "$teeth/roadmap/tasks/NEW-teeth.md" NEW backlog "teeth"

  local log="$dir/teeth.log" rc=0
  (
    cd "$teeth"
    hook_env
    bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-teeth.md"
  ) >"$log" 2>&1 || rc=$?

  if ((rc == 0)); then
    echo "✗ Phase F has no teeth — an un-narrowed pre-commit audit did not fail the writer; this phase would go green on an un-narrowed-audit regression" >&2
    return 1
  fi
  # Pinned to the peer's own filename, not just "any non-zero exit", so this can't pass on an
  # unrelated failure that happens to also return non-zero.
  if ! grep -q 'NEW-peer-session.md' "$log"; then
    echo "✗ phase_f_teeth: --create failed but not because of the peer's untracked file — see log for the real cause" >&2
    sed 's/^/    /' "$log" >&2
    return 1
  fi

  echo "✓ Phase F teeth check — un-narrowed audit correctly failed the writer over NEW-peer-session.md"
  return 0
}

# ---------------------------------------------------------------------------
# Phase F — real hooks installed. Same shared-clone, create-vs-flip topology as E minus the
# behind-origin start (that rebase path is already proven there; this phase's own variable is the
# hook, not the sync), except the clone's real lefthook.yml is installed first so every commit a
# racer or flipper makes runs the actual pre-commit `roadmap-audit.sh --tracked-only` job instead
# of no hook at all — the one thing A-E structurally cannot see, since they all disable hooks to
# isolate the lock from every other reason a commit can fail.
# ---------------------------------------------------------------------------
phase_f() {
  local F=3
  echo "→ Phase F — real lefthook hooks installed ($N create racers, $F status flips, one shared clone)"
  local dir="$TMP/phaseF"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  local k flip_id
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    write_task "$dir/seed/roadmap/tasks/${flip_id}-flip-target-$k.md" "$flip_id" backlog "flip target $k"
  done
  git_q -C "$dir/seed" add -A || { echo "✗ seeding flip targets: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed flip targets" ||
    { echo "✗ seeding flip targets: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding flip targets: push failed — flip targets never landed" >&2; return 1; }

  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }
  resolve_lefthook || return 1
  install_hooks "$dir/shared" || return 1

  local i=1
  while ((i <= N)); do
    write_task "$dir/shared/roadmap/tasks/NEW-racer-$i.md" NEW backlog "racer $i"
    i=$((i + 1))
  done

  local witness="$dir/witness"
  local pids=() logs=()
  i=1
  while ((i <= N)); do
    (
      cd "$dir/shared"
      hook_env
      ROADMAP_LOCK_WITNESS="$witness" bash .claude/bin/roadmap-status.sh --create "roadmap/tasks/NEW-racer-$i.md"
    ) >"$dir/racer-$i.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/racer-$i.log")
    i=$((i + 1))
  done
  for ((k = 1; k <= F; k++)); do
    flip_id="TASK-$((k + 1))"
    (
      cd "$dir/shared"
      hook_env
      ROADMAP_LOCK_WITNESS="$witness" bash .claude/bin/roadmap-status.sh "$flip_id" in-dev
    ) >"$dir/flip-$k.log" 2>&1 &
    pids+=("$!")
    logs+=("$dir/flip-$k.log")
  done

  local rcs=() pid rc
  for pid in "${pids[@]}"; do
    rc=0
    wait "$pid" || rc=$?
    rcs+=("$rc")
  done

  local pairs=() j=0
  while ((j < ${#logs[@]})); do
    pairs+=("${logs[$j]}" "${rcs[$j]}")
    j=$((j + 1))
  done
  if ! assert_phase "$dir/seed" "$N" "$dir" "$witness" \
    "Phase F PASS — $N create racers + $F status flips in one clone with the repo's real lefthook pre-commit hook installed, \$UNIQUE_N distinct ids, no collision, all flips succeeded, no witness overlap" \
    "${pairs[@]}"; then
    echo "--- flippers ---" >&2
    for ((k = 1; k <= F; k++)); do
      echo "--- flip $k ---" >&2
      cat "$dir/flip-$k.log" >&2
    done
    return 1
  fi

  assert_hook_ran "${logs[@]}" || return 1

  local flip_pairs=()
  for ((k = 1; k <= F; k++)); do
    flip_pairs+=("$dir/flip-$k.log" "${rcs[$((N + k - 1))]}")
  done
  assert_flippers_succeeded "${flip_pairs[@]}" || return 1

  phase_f_teeth "$dir"
}

# ---------------------------------------------------------------------------
# Phase G — stranded local flip. Reproduces the strand deterministically: --no-push commits the flip
# locally without ever racing a real push, then a bare re-run of the same flip in the same clone
# must publish it instead of reporting "nothing to do" (the pre-fix behavior, since CURRENT already
# reads back as LABEL by then). Asserted against origin's OWN copy of the file, not the clone's
# working tree, since the working tree already showed the new status even under the bug.
# ---------------------------------------------------------------------------
phase_g() {
  echo "→ Phase G — stranded local flip published by a bare re-run"
  local dir="$TMP/phaseG"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  write_task "$dir/seed/roadmap/tasks/TASK-2-stranded.md" TASK-2 backlog "stranded flip target"
  git_q -C "$dir/seed" add -A || { echo "✗ seeding stranded target: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed stranded flip target" ||
    { echo "✗ seeding stranded target: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding stranded target: push failed — target never landed" >&2; return 1; }

  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  local log1="$dir/strand.log" rc1=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-2 in-dev --no-push ) >"$log1" 2>&1 || rc1=$?
  if ((rc1 != 0)); then
    echo "✗ the --no-push flip itself failed (rc=$rc1) — can't test the republish path" >&2
    sed 's/^/    /' "$log1" >&2
    return 1
  fi

  # The commit is local-only at this point: confirm origin still shows the OLD status, so the
  # assertion below can't pass by accident on a push that already happened.
  local before
  before="$(git_q --git-dir="$dir/origin.git" show main:roadmap/tasks/TASK-2-stranded.md | grep '^status:')"
  if [[ "$before" != "status: backlog" ]]; then
    echo "✗ origin already shows '$before' after --no-push — the strand setup is broken" >&2
    return 1
  fi

  local log2="$dir/republish.log" rc2=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-2 in-dev ) >"$log2" 2>&1 || rc2=$?
  if ((rc2 != 0)); then
    echo "✗ the bare re-run did not publish the stranded flip (rc=$rc2)" >&2
    sed 's/^/    /' "$log2" >&2
    return 1
  fi

  local after
  after="$(git_q --git-dir="$dir/origin.git" show main:roadmap/tasks/TASK-2-stranded.md | grep '^status:')"
  if [[ "$after" != "status: in-dev" ]]; then
    echo "✗ origin still shows '$after' after the bare re-run — the stranded flip never reached it" >&2
    sed 's/^/    /' "$log2" >&2
    return 1
  fi

  echo "✓ Phase G PASS — a locally-committed, unpushed status flip was published by a bare re-run in the same clone"
  return 0
}

# ---------------------------------------------------------------------------
# Phase H — genuinely already-published flip. The regression guard for the two bugs a naive
# is-ancestor fix introduces (see roadmap-status.sh's origin_field comment): a bare re-run of a
# flip that already reached origin must exit 0 WITHOUT pushing anything (false positive would
# re-push, possibly carrying along an unrelated local commit), and --dry-run / --no-push against
# that same already-published flip must read sensibly rather than implying a push almost happened.
# Asserted against origin's own commit hash, not the clone's working tree: a false-positive push
# would still leave the working tree looking identical.
# ---------------------------------------------------------------------------
phase_h() {
  echo "→ Phase H — genuinely already-published flip stays a no-op"
  local dir="$TMP/phaseH"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  write_task "$dir/seed/roadmap/tasks/TASK-3-published.md" TASK-3 backlog "already-published flip target"
  git_q -C "$dir/seed" add -A || { echo "✗ seeding published target: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed already-published flip target" ||
    { echo "✗ seeding published target: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding published target: push failed — target never landed" >&2; return 1; }

  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  local log1="$dir/flip.log" rc1=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-3 in-dev ) >"$log1" 2>&1 || rc1=$?
  if ((rc1 != 0)); then
    echo "✗ the real flip+push failed (rc=$rc1) — can't test the already-published no-op path" >&2
    sed 's/^/    /' "$log1" >&2
    return 1
  fi

  local hash_before
  hash_before="$(git_q --git-dir="$dir/origin.git" rev-parse main)"

  local log2="$dir/rerun.log" rc2=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-3 in-dev ) >"$log2" 2>&1 || rc2=$?
  if ((rc2 != 0)); then
    echo "✗ the bare re-run of an already-published flip failed (rc=$rc2)" >&2
    sed 's/^/    /' "$log2" >&2
    return 1
  fi
  if ! grep -q "is already in-dev — nothing to do" "$log2"; then
    echo "✗ the bare re-run of an already-published flip did not report 'nothing to do'" >&2
    sed 's/^/    /' "$log2" >&2
    return 1
  fi

  local hash_after_rerun
  hash_after_rerun="$(git_q --git-dir="$dir/origin.git" rev-parse main)"
  if [[ "$hash_after_rerun" != "$hash_before" ]]; then
    echo "✗ COLLISION — a bare re-run of an already-published flip pushed something: origin moved $hash_before -> $hash_after_rerun" >&2
    return 1
  fi

  local log3="$dir/dryrun.log" rc3=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-3 in-dev --dry-run ) >"$log3" 2>&1 || rc3=$?
  if ((rc3 != 0)); then
    echo "✗ --dry-run against an already-published flip failed (rc=$rc3)" >&2
    sed 's/^/    /' "$log3" >&2
    return 1
  fi
  if grep -q "would push HEAD" "$log3"; then
    echo "✗ --dry-run against an already-published flip falsely implied a push was needed" >&2
    sed 's/^/    /' "$log3" >&2
    return 1
  fi
  if ! grep -q "is already in-dev — nothing to do" "$log3"; then
    echo "✗ --dry-run against an already-published flip did not report 'nothing to do'" >&2
    sed 's/^/    /' "$log3" >&2
    return 1
  fi

  local log4="$dir/nopush.log" rc4=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-3 in-dev --no-push ) >"$log4" 2>&1 || rc4=$?
  if ((rc4 != 0)); then
    echo "✗ --no-push against an already-published flip failed (rc=$rc4)" >&2
    sed 's/^/    /' "$log4" >&2
    return 1
  fi
  if grep -q "push skipped (--no-push) — the flip stays local" "$log4"; then
    echo "✗ --no-push against an already-published flip falsely claimed a local-only flip stayed local — nothing was flipped locally in the first place" >&2
    sed 's/^/    /' "$log4" >&2
    return 1
  fi
  if ! grep -q "is already in-dev — nothing to do" "$log4"; then
    echo "✗ --no-push against an already-published flip did not report 'nothing to do'" >&2
    sed 's/^/    /' "$log4" >&2
    return 1
  fi

  local hash_after_all
  hash_after_all="$(git_q --git-dir="$dir/origin.git" rev-parse main)"
  if [[ "$hash_after_all" != "$hash_before" ]]; then
    echo "✗ COLLISION — --dry-run/--no-push against an already-published flip pushed something: origin moved $hash_before -> $hash_after_all" >&2
    return 1
  fi

  # The actual regression this phase exists to catch: local main ahead of the flip's own already-
  # published state, but for a reason that has NOTHING to do with this flip — an unrelated commit
  # from another --file/--create call sharing this same checkout. Neither the old buggy
  # `git merge-base --is-ancestor HEAD origin/main` predicate NOR this fix could be told apart by
  # the assertions above alone: local HEAD there was always exactly origin/main (no unrelated
  # commit ever existed), so is-ancestor and origin_field agreed by accident. Seeding one here is
  # what actually stresses the difference — is-ancestor would see local HEAD ahead of origin and
  # wrongly conclude "not published yet," re-pushing the unrelated commit right along with it.
  echo unrelated >"$dir/shared/.selftest-unrelated"
  git_q -C "$dir/shared" add -A || { echo "✗ seeding unrelated commit: git add failed" >&2; return 1; }
  git_q -C "$dir/shared" commit --quiet -m "unrelated local-only commit, never pushed" ||
    { echo "✗ seeding unrelated commit: git commit failed" >&2; return 1; }

  local log5="$dir/rerun-ahead.log" rc5=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-3 in-dev ) >"$log5" 2>&1 || rc5=$?
  if ((rc5 != 0)); then
    echo "✗ the bare re-run with an unrelated ahead-of-origin commit failed (rc=$rc5)" >&2
    sed 's/^/    /' "$log5" >&2
    return 1
  fi
  if ! grep -q "is already in-dev — nothing to do" "$log5"; then
    echo "✗ the bare re-run with an unrelated ahead-of-origin commit did not report 'nothing to do' — a false republish would print this differently instead" >&2
    sed 's/^/    /' "$log5" >&2
    return 1
  fi

  local hash_after_unrelated
  hash_after_unrelated="$(git_q --git-dir="$dir/origin.git" rev-parse main)"
  if [[ "$hash_after_unrelated" != "$hash_before" ]]; then
    echo "✗ COLLISION — a bare re-run with an unrelated ahead-of-origin commit pushed something: origin moved $hash_before -> $hash_after_unrelated" >&2
    return 1
  fi
  if git_q --git-dir="$dir/origin.git" ls-tree -r --name-only main | grep -q '.selftest-unrelated'; then
    echo "✗ COLLISION — the unrelated local-only commit landed on origin" >&2
    return 1
  fi

  echo "✓ Phase H PASS — a genuinely already-published flip stayed a no-op under a bare re-run, --dry-run, --no-push, and an unrelated ahead-of-origin local commit alike"
  return 0
}

# ---------------------------------------------------------------------------
# Phase I — working tree stamped, commit never happened. Simulates the exact scenario named in
# roadmap-status.sh's origin_field comment: lefthook's pre-commit roadmap-audit hook rejects a
# flip's commit, so the working tree ends up reading the NEW status while HEAD never moved. The
# blocker this phase guards: before the fix, a bare re-run there hit CURRENT == LABEL, saw
# origin still on the OLD status, and republished by calling push_status_commit directly — which
# just runs `git push` against an unmoved HEAD, so git reports "Everything up-to-date" (exit 0),
# the script prints "pushed to origin/main" and dumps the frontmatter as "proof", and origin is
# left on the OLD status with nothing signaling the problem. The fix commits the pending change
# first; this phase asserts the bare re-run actually does that instead of falsely claiming success.
# ---------------------------------------------------------------------------
phase_i() {
  echo "→ Phase I — working tree stamped but never committed (rejected pre-commit hook) republished by a bare re-run"
  local dir="$TMP/phaseI"
  mkdir -p "$dir"
  mk_origin "$dir" || { echo "✗ mk_origin failed" >&2; return 1; }

  write_task "$dir/seed/roadmap/tasks/TASK-4-uncommitted.md" TASK-4 backlog "uncommitted flip target"
  git_q -C "$dir/seed" add -A || { echo "✗ seeding uncommitted target: git add failed" >&2; return 1; }
  git_q -C "$dir/seed" commit --quiet -m "seed uncommitted flip target" ||
    { echo "✗ seeding uncommitted target: git commit failed" >&2; return 1; }
  git_q -C "$dir/seed" push --quiet origin main ||
    { echo "✗ seeding uncommitted target: push failed — target never landed" >&2; return 1; }

  mk_clone "$dir/origin.git" "$dir/shared" || { echo "✗ mk_clone shared failed" >&2; return 1; }

  # Stands in for a pre-commit hook rejecting the commit: the working tree is stamped to the
  # target status directly, with no commit at all — the file diverges from HEAD, exactly what
  # `git status --porcelain` catches and `git merge-base --is-ancestor HEAD origin/main` cannot,
  # since HEAD itself never moved.
  local target="$dir/shared/roadmap/tasks/TASK-4-uncommitted.md"
  sed -i.bak 's/^status: backlog$/status: in-dev/' "$target" ||
    { echo "✗ stamping working tree failed" >&2; return 1; }
  rm -f "$target.bak"
  if [[ -z "$(git -C "$dir/shared" status --porcelain -- roadmap/tasks/TASK-4-uncommitted.md)" ]]; then
    echo "✗ the working-tree stamp left no pending change — the strand setup is broken" >&2
    return 1
  fi

  local log="$dir/rerun.log" rc=0
  ( cd "$dir/shared" && bash .claude/bin/roadmap-status.sh TASK-4 in-dev ) >"$log" 2>&1 || rc=$?
  if ((rc != 0)); then
    echo "✗ the bare re-run over an uncommitted stamp failed (rc=$rc)" >&2
    sed 's/^/    /' "$log" >&2
    return 1
  fi

  if [[ -n "$(git -C "$dir/shared" status --porcelain -- roadmap/tasks/TASK-4-uncommitted.md)" ]]; then
    echo "✗ the bare re-run left the stamp uncommitted — it should have committed it before republishing" >&2
    sed 's/^/    /' "$log" >&2
    return 1
  fi

  local after
  after="$(git_q --git-dir="$dir/origin.git" show main:roadmap/tasks/TASK-4-uncommitted.md | grep '^status:')"
  if [[ "$after" != "status: in-dev" ]]; then
    echo "✗ origin still shows '$after' after the bare re-run — the false-success bug (push against an unmoved HEAD reporting success) is still present" >&2
    sed 's/^/    /' "$log" >&2
    return 1
  fi

  echo "✓ Phase I PASS — a working-tree stamp with no commit behind it was committed and published by a bare re-run in the same clone"
  return 0
}

# Each phase_x is called as `|| overall=1` below, which disables `set -e` for the entire call
# subtree (this script's own, not the racers' — each racer subshell still runs with its own
# `set -euo pipefail` from roadmap-status.sh). A failing command inside a phase function does not
# abort the script; the phase's own explicit `return 1` checks are what actually catch a failure.
overall=0

phase_a || overall=1
echo
phase_b || overall=1
echo
phase_c || overall=1
echo
phase_d || overall=1
echo
phase_e || overall=1
echo
phase_f || overall=1
echo
phase_g || overall=1
echo
phase_h || overall=1
echo
phase_i || overall=1

echo
if ((overall)); then
  echo "✗ FAIL — one or more phases failed, see above" >&2
else
  echo "✓ PASS — all phases green (independent clones, shared tree, mixed traffic, stale lock, create-vs-flip in one behind-origin clone, create-vs-flip with real lefthook hooks installed, stranded local flip republished, already-published flip stays a no-op, uncommitted working-tree stamp republished)"
fi
exit "$overall"
