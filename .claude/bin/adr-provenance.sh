#!/usr/bin/env bash
#
# adr-provenance.sh — branch-scoped check: does this branch's own new ADR number(s) actually
# belong to it? adr-alloc.sh's remote CAS makes a number impossible to duplicate, but nothing
# stops an agent from hand-picking a free-looking number instead of running --create — the number
# then LOOKS reserved (nothing else claims it) while the tag that actually reserves it belongs to
# a different session's branch. This walks the ADR files this branch adds and checks each one's
# number against its own reservation tag's branch= field (see adr-alloc.sh's allocate_reservation).
#
#   adr-provenance.sh [--base <ref>] [--committed-only]   # default base origin/main
#
# Deliberately NOT a mode of adr-audit.sh: that tool is corpus-scoped and read-only over the whole
# ADR set, while this one is branch-scoped and gate-shaped — wired into the pre-push gate in
# lefthook.yml, glob-gated on docs/decisions/*.md so an unrelated push never pays its network
# round-trip.
#
# --committed-only restricts "the ADR files this branch adds" to what a push actually carries
# (landed commits since the merge base) and drops the staged/untracked sources below. lefthook's
# pre-push job passes it: pre-push only ever sees what is about to leave the machine, and without
# this flag an untracked, abandoned docs/decisions/NNNN-*.md left over from a changed plan — not
# part of the push at all — would block every subsequent push from the clone. The default (no
# flag) keeps staged + untracked, which is what makes a standalone run before FINISH meaningful.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

DECISIONS_DIR="docs/decisions"
BASE="origin/main"
COMMITTED_ONLY=0

die() {
  echo "✗ $*" >&2
  exit 1
}

while (($#)); do
  case "$1" in
    --base)
      [[ $# -ge 2 ]] || die "--base needs a ref"
      # git itself would otherwise happily hand "$2" to `git diff` as an option (e.g.
      # --upload-pack=...) instead of a revision — reject it here, at parse time, not by hoping
      # the later `git diff` call fails loudly.
      case "$2" in
        -*) die "--base value '$2' looks like an option, not a ref" ;;
      esac
      BASE="$2"
      shift
      ;;
    --committed-only)
      COMMITTED_ONLY=1
      ;;
    *)
      echo "usage: adr-provenance.sh [--base <ref>] [--committed-only]" >&2
      exit 1
      ;;
  esac
  shift
done

# The leading + on the tags refspec matters: a local adr-* tag this clone already holds (e.g. one
# it just reserved itself) would otherwise reject the update as a non-fast-forward instead of
# syncing it to the remote's real state. Either fetch failing is a hard die — this check is
# worthless against stale state.
git fetch --quiet origin main ||
  die "fetch of origin/main failed — this check is worthless against stale state"
git fetch --quiet origin '+refs/tags/adr-*:refs/tags/adr-*' ||
  die "fetch of reservation tags failed — this check is worthless against stale state"

# `git fetch` writes FETCH_HEAD and returns success even when $BASE names nothing this clone has
# (a --single-branch clone, or a plain --base typo) — it fetched origin/main fine, it just never
# had to touch $BASE to do it. Validate $BASE resolves before trusting any diff against it: a gate
# that reports "no new ADR numbers" because it silently couldn't compute its input is worse than
# no gate.
git rev-parse --verify --quiet "${BASE}^{commit}" >/dev/null ||
  die "--base '$BASE' does not resolve to a commit — check the ref name"

# The ADR files this branch adds, from up to three sources:
#   committed  (always)                      — landed since the merge base (three-dot: an ADR
#                                               that landed on $BASE independently is not this
#                                               branch's to justify).
#   staged     (skipped by --committed-only)  — the git-mv window: adr-alloc.sh --rekey stages a
#                                               rename that is neither committed nor untracked
#                                               until the branch's own commit picks it up.
#   untracked  (skipped by --committed-only)  — --create leaves the file uncommitted by design; a
#                                               standalone run before FINISH must still see it.
# --no-renames on both diffs: git's default rename detection classifies a rekeyed number (a git
# mv) as R, not A, so --diff-filter=A alone silently misses it — the exact operation whose entire
# purpose is number surgery. `--no-renames` forces the destination path to show up as an addition.
committed="$(git diff --name-only --diff-filter=A --no-renames "${BASE}...HEAD" -- "$DECISIONS_DIR")" ||
  die "git diff against $BASE failed — cannot compute what this branch added; a gate that reads that as \"nothing added\" would be worse than no gate"

staged="" untracked=""
if ((! COMMITTED_ONLY)); then
  staged="$(git diff --name-only --diff-filter=A --no-renames --cached -- "$DECISIONS_DIR")" ||
    die "git diff --cached failed — cannot compute what this branch added"
  untracked="$(git ls-files --others --exclude-standard -- "$DECISIONS_DIR")" ||
    die "git ls-files --others failed — cannot compute what this branch added"
fi

# grep legitimately finds nothing when this branch adds no ADR — that is not a failure, hence the
# trailing `|| true` here (and only here, not on any of the git calls above).
FILES="$(
  printf '%s\n%s\n%s\n' "$committed" "$staged" "$untracked" |
    grep -E "^${DECISIONS_DIR}/[0-9][0-9][0-9][0-9]-.*\.md\$" | sort -u || true
)"

NUMBERS="$(printf '%s\n' "$FILES" |
  sed -n "s|^${DECISIONS_DIR}/\\([0-9][0-9][0-9][0-9]\\)-.*\\.md\$|\\1|p" | sort -u)"

if [[ -z "$NUMBERS" ]]; then
  echo "✓ no new ADR numbers on this branch"
  exit 0
fi

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[[ "$BRANCH" != "HEAD" ]] ||
  die "on a detached HEAD — a reservation cannot be attributed to a branch; check out the task branch and retry"

FAILED=0
for id in $NUMBERS; do
  ref="refs/tags/adr-$id"

  # A transport failure (unreachable remote, auth) and "the remote has no such tag" must not be
  # conflated — the former is not evidence of hand-picking. Capture the exit status separately
  # rather than folding it into `|| true`, which would read both the same way.
  ls_remote_out="$(git ls-remote --tags origin "$ref" 2>&1)" && ls_remote_rc=0 || ls_remote_rc=$?
  if ((ls_remote_rc != 0)); then
    die "adr-$id: git ls-remote origin $ref failed — $ls_remote_out"
  fi
  if [[ -z "$ls_remote_out" ]]; then
    echo "✗ adr-$id was never reserved — the number was hand-picked, not allocated" >&2
    echo "  the number is an output of .claude/bin/adr-alloc.sh --create <slug>, never an input" >&2
    FAILED=1
    continue
  fi

  # Same split as above: a real cat-file failure is not the same thing as "this ref resolves to a
  # non-tag object" (a lightweight tag, which resolves straight to the commit it names).
  ref_type="$(git cat-file -t "$ref" 2>&1)" && ref_type_rc=0 || ref_type_rc=$?
  if ((ref_type_rc != 0)); then
    die "adr-$id: git cat-file -t $ref failed — $ref_type"
  fi
  if [[ "$ref_type" != "tag" ]]; then
    # A *lightweight* reservation tag is not a valid reservation at all — it can silently no-op
    # ("Everything up-to-date") on a collision instead of rejecting it the way a fresh annotated
    # tag object does. Every adr-* tag adr-alloc.sh has ever pushed is annotated, so a lightweight
    # one here can only be hand-made — exactly what this check exists to catch.
    echo "✗ adr-$id reservation is a lightweight tag ($ref_type object), not an annotated tag — not a valid reservation" >&2
    echo "  the number is an output of .claude/bin/adr-alloc.sh --create <slug>, never an input" >&2
    FAILED=1
    continue
  fi

  # git ref names cannot contain whitespace, so [^[:space:]]* stops cleanly at the next field
  # (pid=) without needing to parse it. Anchored to the literal message form allocate_reservation
  # writes (^adr-alloc reservation branch=…), not just to "any line with branch=" — the tagger
  # header precedes the message and can carry an unrelated branch=-looking string (e.g. in a
  # tagger name), so matching any line, or taking the last match on a line via a greedy `.*`,
  # would let that spoof the real field. `{p;q;}` on the matching address quits after the first
  # (and only legitimate) match instead of piping to `head -1`, which can take SIGPIPE under
  # `pipefail` and abort the whole script with no diagnostic.
  tag_branch="$(git cat-file -p "$ref" |
    sed -n '/^adr-alloc reservation branch=/{s/^adr-alloc reservation branch=\([^[:space:]]*\).*/\1/p;q;}')"
  if [[ -z "$tag_branch" ]]; then
    # Every reservation adr-alloc.sh writes carries branch=, so a tag without it either predates
    # that field (check its tagger date against when the field was introduced) or was made by
    # hand. Either way it attributes the number to nobody, and the recovery below is the same.
    echo "✗ adr-$id is unattributable — its reservation tag carries no branch= field" >&2
    echo "  the number is an output of .claude/bin/adr-alloc.sh --create <slug>, never an input" >&2
    echo "  a genuinely-own pre-attribution reservation is cleared by moving its ADR file aside and running adr-alloc.sh --release, before re-allocating with --create" >&2
    FAILED=1
    continue
  fi

  if [[ "$tag_branch" != "$BRANCH" ]]; then
    echo "✗ adr-$id is reserved by branch '$tag_branch', not the current branch '$BRANCH'" >&2
    echo "  the number is an output of .claude/bin/adr-alloc.sh --create <slug>, never an input" >&2
    FAILED=1
    continue
  fi

  echo "✓ adr-$id reserved by this branch ($BRANCH)"
done

((FAILED == 0)) || exit 1
