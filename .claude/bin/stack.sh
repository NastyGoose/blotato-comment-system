#!/usr/bin/env bash
#
# stack.sh — per-clone dev port-block registry for yourproject.
# Run from the PRIMARY checkout (the registry lives here; clones don't get it).
#
#   stack.sh allocate <clone-path> <branch>   → prints the allocated BASE port
#   stack.sh status                           → blocks vs live listeners vs dirs
#   stack.sh free <clone-path|block> [--dry-run]
#                                              → kill the block's listeners, release it
#
# Blocks: 10000 + N*100. Offsets: the app's dev server +00 (WEB_PORT),
# a second local service (preview, API, …) +01 (EXTRA_PORT).
set -euo pipefail

PRIMARY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REGISTRY="$PRIMARY/.claude/local/port-registry.json"
BASE_START=10000
BLOCK_SIZE=100
MAX_BLOCKS=50
OFFSETS=(0 1)
DRY_RUN=0

ensure_registry() {
  mkdir -p "$(dirname "$REGISTRY")"
  [[ -f "$REGISTRY" ]] || printf '{"blocks":{}}\n' > "$REGISTRY"
}

is_port_listening() {
  lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
}

block_ports_free() {
  local base=$1 off
  for off in "${OFFSETS[@]}"; do
    if is_port_listening $((base + off)); then return 1; fi
  done
  return 0
}

cmd_allocate() {
  local clone_path=$1 branch=$2 base i
  ensure_registry
  for ((i = 0; i < MAX_BLOCKS; i++)); do
    base=$((BASE_START + i * BLOCK_SIZE))
    if jq -e --arg b "$base" '.blocks[$b]' "$REGISTRY" >/dev/null; then
      continue
    fi
    if ! block_ports_free "$base"; then
      echo "  · block $base skipped: a port is already listening" >&2
      continue
    fi
    jq --arg b "$base" --arg p "$clone_path" --arg br "$branch" \
      --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '.blocks[$b] = {path: $p, branch: $br, allocatedAt: $t}' \
      "$REGISTRY" > "$REGISTRY.tmp" && mv "$REGISTRY.tmp" "$REGISTRY"
    echo "$base"
    return 0
  done
  echo "✗ no free port block in $BASE_START..$((BASE_START + MAX_BLOCKS * BLOCK_SIZE - 1))" >&2
  return 1
}

cmd_status() {
  ensure_registry
  local count
  count="$(jq '.blocks | length' "$REGISTRY")"
  echo "Registry: $REGISTRY ($count block(s))"
  jq -r '.blocks | to_entries[] | "\(.key)\t\(.value.path)\t\(.value.branch)\t\(.value.allocatedAt)"' \
    "$REGISTRY" | while IFS=$'\t' read -r base path branch at; do
    local state="live"
    [[ -d "$path" ]] || state="STALE (dir gone — run: stack.sh free $base)"
    if [[ "$state" == "live" ]] && block_ports_free "$base"; then
      state="allocated (nothing listening)"
    fi
    echo "  $base  $branch  $path  [$state]  since $at"
  done
  echo "Primary checkout is not registered. It uses the defaults (web 3000, extra 3001)."
}

kill_block_listeners() {
  local base=$1 off port pid
  for off in "${OFFSETS[@]}"; do
    port=$((base + off))
    local -a pids=()
    while IFS= read -r pid; do
      [[ -n "$pid" ]] && pids+=("$pid")
    done < <(lsof -nP -tiTCP:"$port" -sTCP:LISTEN 2>/dev/null || true)
    ((${#pids[@]})) || continue

    if ((DRY_RUN)); then
      echo "  would send TERM then KILL to ${#pids[@]} listener(s) on port $port: ${pids[*]}"
      continue
    fi

    echo "  · sending TERM to ${#pids[@]} listener(s) on port $port: ${pids[*]}"
    kill -TERM "${pids[@]}" 2>/dev/null || true
    sleep 1

    local -a survivors=()
    for pid in "${pids[@]}"; do
      kill -0 "$pid" 2>/dev/null && survivors+=("$pid")
    done
    if ((${#survivors[@]})); then
      echo "  ! killing ${#survivors[@]} survivor(s) on port $port: ${survivors[*]}"
      kill -KILL "${survivors[@]}" 2>/dev/null || true
    fi
  done
}

cmd_free() {
  local key=$1 base
  ensure_registry
  if [[ "$key" =~ ^[0-9]+$ ]]; then
    base="$key"
    if ! jq -e --arg b "$base" '.blocks[$b]' "$REGISTRY" >/dev/null; then
      echo "  ! block $base is not a registered port block — skipping listener kill" >&2
      base=""
    fi
  else
    key="$(cd "$key" 2>/dev/null && pwd || echo "$key")"
    base="$(jq -r --arg p "$key" \
      '.blocks | to_entries[] | select(.value.path == $p) | .key' "$REGISTRY" | head -1)"
  fi
  [[ -n "$base" ]] && kill_block_listeners "$base"

  if ((DRY_RUN)); then
    return 0
  fi

  if [[ "$key" =~ ^[0-9]+$ ]]; then
    jq --arg b "$key" 'del(.blocks[$b])' "$REGISTRY" > "$REGISTRY.tmp"
  else
    jq --arg p "$key" '.blocks |= with_entries(select(.value.path != $p))' \
      "$REGISTRY" > "$REGISTRY.tmp"
  fi
  mv "$REGISTRY.tmp" "$REGISTRY"
  echo "✓ freed. $(jq '.blocks | length' "$REGISTRY") block(s) remain."
}

case "${1:-}" in
  allocate) shift; cmd_allocate "$@" ;;
  status)   cmd_status ;;
  free)
    shift
    ARGS=()
    for arg in "$@"; do
      case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        *)         ARGS+=("$arg") ;;
      esac
    done
    cmd_free "${ARGS[@]}"
    ;;
  *) echo "Usage: stack.sh allocate <clone-path> <branch> | status | free <clone-path|block> [--dry-run]" >&2; exit 1 ;;
esac
