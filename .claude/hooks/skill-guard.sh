#!/usr/bin/env bash
# PreToolUse guard for the Skill tool. Blocks skills whose workflow actively conflicts
# with WORKFLOW.md's hard rules. Idle-but-harmless plugin skills are not listed here —
# only ones that would steer the session against a binding rule if they fired.
set -u
SKILL="$(jq -r '.tool_input.skill // .tool_input.skill_name // empty' 2>/dev/null)"
[ -z "$SKILL" ] && exit 0
case "$SKILL" in
  superpowers:finishing-a-development-branch)
    echo "BLOCKED by .claude/hooks/skill-guard.sh: this skill offers a local-merge/cleanup menu, but merging here is governed by WORKFLOW.md hard rule 1 — squash-merge via 'gh pr merge --squash' on a fully green gate only. Follow the FINISH/MERGE steps in /dispatch-task (or /fix) instead." >&2
    exit 2
    ;;
esac
exit 0
