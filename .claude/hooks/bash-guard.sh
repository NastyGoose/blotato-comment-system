#!/usr/bin/env bash
# PreToolUse guard for Bash commands. Reads the hook JSON on stdin, blocks (exit 2)
# commands that violate WORKFLOW.md's hard rules or an agent's contract.
#
# Modes (first argument):
#   session      — every session: no `gh pr merge --admin`, no force push, no push to
#                  main/HEAD:main (metadata pushes go through roadmap-status.sh, which the
#                  hook never sees), no `npx` (pnpm dlx), no `--no-verify`/-n on git commit.
#   no-commit    — stage agents that build but never integrate (implementer, roadmap-runner):
#                  session mode + no git commit/push/merge/rebase/cherry-pick/tag/reset,
#                  no `gh pr`/`gh api` mutations.
#   read-only-git — observing agents (reviewer, verifier, live-verifier): no-commit mode +
#                  no git add/stash/checkout/switch/restore/clean — the tree is evidence.
#
# A block is final: it enforces a rule from WORKFLOW.md / the agent definition. Do not
# route around it (no scripts wrapping git, no alternate binaries) — stop and report.
#
# Matching notes (hard-won):
#   - The command is split into segments on ;, &&, ||, |, & and newlines, and every rule
#     is evaluated PER SEGMENT. Rules that pair two checks (`git push` + `origin main`)
#     otherwise cross-match across unrelated sub-commands: unsplit,
#     `git fetch origin main && git push origin --delete <branch>` satisfies both halves
#     of the push-to-main rule and is denied, though neither sub-command pushes to main.
#     The split is quote-blind: an operator inside a quoted string still splits, which
#     can only over-block, never under-block.
#   - Anchored on (^|[[:space:]]) within a segment so `cd sub && git commit` is caught.
#   - Flags may appear in any order (`gh pr merge 12 --admin` matches), so we test the
#     whole segment per rule instead of prefix-globbing.
#   - `git -C <path>` and long/short flags between `git` and the subcommand are covered.
set -u

MODE="${1:-session}"

CMD="$(jq -r '.tool_input.command // empty' 2>/dev/null)"
# Fail open only on unreadable input; permissions.deny in settings.json backstops the
# literal forms.
[ -z "$CMD" ] && exit 0

B='(^|[[:space:]])'
# `git` plus any flags (incl. `-C <path>`) before the subcommand.
GIT="${B}git([[:space:]]+-C[[:space:]]+[^[:space:]]+|[[:space:]]+--[a-zA-Z-]+(=[^[:space:]]+)?|[[:space:]]+-[a-zA-Z])*[[:space:]]+"

deny() {
  echo "BLOCKED by .claude/hooks/bash-guard.sh ($MODE): $1" >&2
  exit 2
}

SEG=""
has() { printf '%s' "$SEG" | grep -qE "$1"; }

check_segment() {
  # --- session rules (always) ---
  if has "${B}gh[[:space:]]+pr[[:space:]]+merge" && has "(^|[[:space:]])--admin([[:space:]=]|$)"; then
    deny "gh pr merge --admin violates WORKFLOW.md hard rule 1 — merge only on a fully green gate. A red or pending check means stop and report; there is no bypass route."
  fi
  if has "${GIT}push\b" && has "(^|[[:space:]])(-f|--force|--force-with-lease)([[:space:]=]|$)"; then
    deny "force-push is never part of this pipeline (WORKFLOW.md hard rule 1). If a push is rejected, report it — the divergence is information, not an obstacle."
  fi
  if has "${GIT}push\b" && has "${B}origin[[:space:]]+(main|HEAD:main)([[:space:]]|$)" ; then
    deny "direct pushes to main are forbidden — code reaches main only via a squash-merged PR; roadmap metadata goes through .claude/bin/roadmap-status.sh (WORKFLOW.md engineering standards)."
  fi
  if has "${GIT}push\b" && has ":main([[:space:]]|$)"; then
    deny "pushing a refspec onto main is forbidden — code reaches main only via a squash-merged PR (WORKFLOW.md hard rule 1)."
  fi
  if has "${GIT}commit\b" && has "(^|[[:space:]])(-n|--no-verify)([[:space:]]|$)"; then
    deny "--no-verify skips the lefthook gate. Fix what the hook rejects instead of bypassing it."
  fi
  if has "${B}npx[[:space:]]"; then
    deny "this repo uses pnpm dlx, not npx (CLAUDE.md, Tooling)."
  fi

  [ "$MODE" = "session" ] && return 0

  # --- no-commit rules (stage agents that never integrate) ---
  if has "${GIT}(commit|push|merge|rebase|cherry-pick|tag|reset)\b"; then
    deny "this agent never commits, pushes, or rewrites history — that is the orchestrator's job at FINISH (agent contract). Report your changes and stop."
  fi
  if has "${B}gh[[:space:]]+(pr|api|release)\b"; then
    deny "this agent never opens, edits, or merges PRs — the orchestrator owns GitHub interaction (agent contract). Report and stop."
  fi

  [ "$MODE" = "no-commit" ] && return 0

  # --- read-only-git rules (observing agents) ---
  if has "${GIT}(add|stash|checkout|switch|restore|clean)\b"; then
    deny "this agent observes and reports; it never mutates the working tree (agent contract). Describe what you would change instead."
  fi
  return 0
}

while IFS= read -r SEG; do
  [ -n "$SEG" ] && check_segment
done <<EOF
$(printf '%s' "$CMD" | sed -E 's/\|\||&&|[;&|]/\n/g')
EOF

exit 0
