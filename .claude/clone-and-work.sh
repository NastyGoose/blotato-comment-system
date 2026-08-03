#!/usr/bin/env bash
#
# clone-and-work.sh — clone THIS repo into a sibling dir, create a fresh branch,
# install dependencies, allocate a two-port block, and write the clone's
# app .env (WEB_PORT, EXTRA_PORT) so its dev server never collides with the
# primary or other clones. `apps/web` below is this scaffold's example location
# for that app — point it at wherever your dev server reads its ports from.
#
# Usage (run from anywhere inside the source checkout):
#   bash .claude/clone-and-work.sh <branch-name> [dest-dir] [source-repo]
set -euo pipefail

BRANCH="${1:-}"
if [[ -z "$BRANCH" ]]; then
  echo "✗ Usage: bash .claude/clone-and-work.sh <branch-name> [dest-dir] [source-repo]" >&2
  exit 1
fi

SRC="${3:-$(git rev-parse --show-toplevel)}"
SRC="$(cd "$SRC" && pwd)"
REPO_NAME="$(basename "$SRC")"
SLUG="$(printf '%s' "$BRANCH" | tr '/ ' '--' | tr -cd '[:alnum:]-_')"
DEST="${2:-$SRC/../${REPO_NAME}-${SLUG}}"

if [[ -e "$DEST" ]]; then
  echo "✗ Destination already exists: $DEST" >&2
  exit 1
fi

echo "→ Cloning $SRC → $DEST"
git clone --quiet "$SRC" "$DEST"
DEST="$(cd "$DEST" && pwd)"

if UPSTREAM="$(git -C "$SRC" remote get-url origin 2>/dev/null)"; then
  git -C "$DEST" remote set-url origin "$UPSTREAM"
  echo "  · origin → $UPSTREAM"
fi

echo "→ Creating branch $BRANCH"
git -C "$DEST" checkout -q -b "$BRANCH"

# The flow is tracked, so it arrives with the clone. Only the untracked plugin
# settings need copying; the port registry (.claude/local/) stays primary-only.
if [[ -f "$SRC/.claude/settings.local.json" && ! -e "$DEST/.claude/settings.local.json" ]]; then
  cp "$SRC/.claude/settings.local.json" "$DEST/.claude/settings.local.json"
fi

echo "→ Installing dependencies"
if ! (cd "$DEST" && pnpm install); then
  echo "  ✗ pnpm install failed — run it manually in $DEST before 'pnpm dev'" >&2
fi

echo "→ Verifying the git hooks are installed"
HOOK="$(git -C "$DEST" rev-parse --git-path hooks/pre-commit)"   # honours core.hooksPath
case "$HOOK" in /*) ;; *) HOOK="$DEST/$HOOK" ;; esac
if [[ ! -x "$HOOK" ]] || ! grep -q call_lefthook "$HOOK"; then
  echo "✗ $DEST has no lefthook pre-commit hook — dependency install did not complete." >&2
  echo "  Setup stopped before the port block and apps/web/.env, so this clone is NOT usable as-is." >&2
  echo "  Once 'pnpm install' works, remove it and re-run:" >&2
  echo "    rm -rf $DEST" >&2
  echo "    bash $SRC/.claude/clone-and-work.sh $BRANCH" >&2
  exit 1
fi

echo "→ Allocating a port block"
BASE="$(bash "$SRC/.claude/bin/stack.sh" allocate "$DEST" "$BRANCH")"
WEB_PORT=$((BASE + 0)); EXTRA_PORT=$((BASE + 1))
echo "  · block $BASE (web=$WEB_PORT extra=$EXTRA_PORT)"

# Replace-or-append so the override wins regardless of dotenv parser precedence.
set_env_key() {
  local file=$1 key=$2 value=$3
  touch "$file"
  if grep -q "^${key}=" "$file"; then
    sed -i '' "s|^${key}=.*|${key}=${value}|" "$file"
  else
    printf '%s=%s\n' "$key" "$value" >> "$file"
  fi
}

echo "→ Writing the clone's apps/web/.env"
if [[ -f "$SRC/apps/web/.env" ]]; then
  cp "$SRC/apps/web/.env" "$DEST/apps/web/.env"
fi
set_env_key "$DEST/apps/web/.env" WEB_PORT "$WEB_PORT"
set_env_key "$DEST/apps/web/.env" EXTRA_PORT "$EXTRA_PORT"

cat <<DONE

✓ Clone ready on port block $BASE.
    cd $DEST
    pnpm dev              # dev server http://localhost:$WEB_PORT

Port $EXTRA_PORT is reserved for a second local service (preview, API, …).
When the branch is merged, one call from $SRC undoes all of this —
branch (here + origin), clone, port block:
    bash "$SRC/.claude/bin/close-out.sh" $BRANCH
DONE
