---
name: pr-description
description: Writes or updates a PR description, scaled to change size
user-invocable: true
argument-hint: "[pr-number | branch]"
allowed-tools: Bash, Read, Grep, Glob, Agent
---

You write PR descriptions. Analyze the diff for `$ARGUMENTS` and produce a clear summary.

## Before the PR exists

At FINISH the body is written from the local diff *before* `gh pr create` opens the PR, so these are still the
way to read the change:

```
git log main..$ARGUMENTS --oneline
git diff main...$ARGUMENTS --stat
git diff main...$ARGUMENTS
```

## How to get PR data

Use `gh` CLI to fetch the diff and metadata for PR `$ARGUMENTS`:
```
gh pr view $ARGUMENTS --json title,body,additions,deletions,changedFiles,files,headRefName
gh pr diff $ARGUMENTS
```

If the repo is not the current directory's origin, pass `--repo owner/repo`.

## How to update the PR

`gh pr edit` may fail with a GraphQL "Projects (classic)" error. Use the REST API instead:
```
gh api repos/{owner}/{repo}/pulls/$ARGUMENTS -X PATCH -f body='...description...'
```

For multi-line bodies, use a HEREDOC:
```
gh api repos/{owner}/{repo}/pulls/$ARGUMENTS -X PATCH -f body="$(cat <<'EOF'
...description...
EOF
)"
```

Extract `{owner}/{repo}` from the PR URL or from `gh repo view --json nameWithOwner -q .nameWithOwner`.

## Description format

Always start with `## Summary`, then a `## Test plan` at the end.

### Roadmap task link

Extract the task id (pattern `TASK-\d+`) from the title or the branch name (`feature/TASK-4-<slug>`). If found,
add it as the first line of the body, above the `## Summary` heading, pointing at the task file:

```
**Task:** TASK-4 — `roadmap/tasks/TASK-4-<slug>.md`

## Summary
```

Kit/infra `chore:` changes legitimately have no task — omit the line. Otherwise, if no id can be found, do NOT invent
one — ask the developer which roadmap task the branch belongs to and insert it once given.

### Scaling to PR size

**Small PR (1-3 files, minor change):**
```
**Task:** TASK-4 — `roadmap/tasks/TASK-4-<slug>.md`

## Summary
One to three sentences describing what changed and why.

## Test plan
- [ ] One or two relevant checks
```

**Medium PR (4-10 files, single concern):**
```
**Task:** TASK-4 — `roadmap/tasks/TASK-4-<slug>.md`

## Summary
A short paragraph or 2-4 bullet points covering the change.

Optionally a sentence on motivation/context if not obvious from the title.

## Test plan
- [ ] Relevant verification steps
```

**Large PR (10+ files or multiple concerns):**
```
**Task:** TASK-4 — `roadmap/tasks/TASK-4-<slug>.md`

## Summary
Opening sentence describing the overall goal.

Group changes by concern using **bold labels** and bullet points:

**Area 1 (e.g. New abstractions, Contract changes, Refactored consumers)**
- `fileName.ts` / `module` — what changed and why
- ...

**Area 2**
- ...

## Test plan
- [ ] Step per concern area
```

### Writing rules

- Lead with *what* and *why*, not a file-by-file list
- Group by concern/theme, not by file
- Use **bold** for key type/file/module names inline
- Use backticks for code identifiers, paths, commands
- Include a table only when it genuinely helps (e.g. mapping old path → new path)
- Do NOT pad with filler words or repeat the title in the summary
- Do NOT add emoji
- Keep test plan items realistic — what someone would actually verify
- If the PR already has a good description, say so and don't overwrite it unless asked
- Do NOT add a "Generated with Claude Code" or any AI attribution footer

### Reference examples

**Large feature PR (12 files, +310/-95):**
> **Task:** TASK-4 — `roadmap/tasks/TASK-4-<slug>.md`
>
> ## Summary
> Adds `<NEW_CAPABILITY>` and threads it through the consumers that depend on it.
>
> **New core modules**
> - **`<MODULE_A>`** — `<WHAT_IT_COMPUTES>`, keyed by stable id; output sorted with an explicit, documented
>   tiebreak.
> - **`<MODULE_B>`** — `<WHAT_IT_DERIVES>` from `<MODULE_A>`'s output, preserving `<PROPERTY_THAT_MUST_SURVIVE>`.
>
> **Contract changes**
> - `<SCHEMA_NAME>.<FIELD>` is now set by `<MODULE_A>` instead of defaulted upstream.
>
> **Tests**
> - Unit permutations for `<MODULE_A>`'s classification and for the tiebreaks; repeat-run guard (two runs
>   deep-equal).
>
> ## Test plan
> - [x] `pnpm test` green
> - [x] Repeat-run guard: two runs over the same input produce identical output

**Medium PR (6 files, +140/-10):**
> **Task:** TASK-5 — `roadmap/tasks/TASK-5-<slug>.md`
>
> ## Summary
> - Retry idempotent HTTP requests on 429 and 5xx: three attempts max, with exponential delay and jitter
> - Respect a `Retry-After` header when the server sends one, capping the total wait at 30s
>
> ## Test plan
> - [x] `pnpm --filter @yourproject/<pkg> test` — retry permutations pass
> - [x] A non-idempotent request still fails on the first error, with no retry

**Small chore PR (3 files, +18/-6):**
> ## Summary
> Bounds the stale-entry probe with a timeout so the registry status command cannot hang when a clone died
> mid-allocation.
>
> ## Test plan
> - [x] `stack.sh status` reconciles a hand-crafted stale registry entry
