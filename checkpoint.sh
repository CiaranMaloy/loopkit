#!/usr/bin/env bash
# Read, write, or resume loop checkpoints in .loop/state/<run-id>.json (gitignored).
# Usage:
#   loopkit/checkpoint.sh write <run-id> <phase> <iteration> [summary-path ...]
#   loopkit/checkpoint.sh read <run-id>
#   loopkit/checkpoint.sh resume <run-id>
set -euo pipefail

STATE_DIR="${LOOP_STATE_DIR:-.loop/state}"

usage() {
  echo "Usage:" >&2
  echo "  $0 write <run-id> <phase> <iteration> [summary-path ...]" >&2
  echo "  $0 read <run-id>" >&2
  echo "  $0 resume <run-id>" >&2
  exit 2
}

if [ "$#" -lt 2 ]; then
  usage
fi

ACTION="$1"
RUN_ID="$2"
shift 2

if ! [[ "$RUN_ID" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Error: invalid run-id '$RUN_ID'" >&2
  exit 2
fi

STATE_FILE="${STATE_DIR}/${RUN_ID}.json"

case "$ACTION" in
  write)
    if [ "$#" -lt 2 ]; then
      usage
    fi
    PHASE="$1"
    ITERATION="$2"
    shift 2
    if ! [[ "$ITERATION" =~ ^[0-9]+$ ]]; then
      echo "Error: iteration must be a non-negative integer (got '$ITERATION')" >&2
      exit 2
    fi

    mkdir -p "$STATE_DIR"
    BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo 'unknown')"
    COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo 'none')"
    UPDATED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    if [ "$#" -gt 0 ]; then
      SUMMARIES_JSON="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
    else
      SUMMARIES_JSON='[]'
    fi

    TMP_FILE="$(mktemp "${STATE_DIR}/.${RUN_ID}.XXXXXX")"
    jq -n \
      --arg run_id "$RUN_ID" \
      --arg phase "$PHASE" \
      --argjson iteration "$ITERATION" \
      --arg branch "$BRANCH" \
      --arg last_commit "$COMMIT" \
      --arg updated_at "$UPDATED_AT" \
      --argjson summaries "$SUMMARIES_JSON" \
      '{
        run_id: $run_id,
        phase: $phase,
        iteration: $iteration,
        branch: $branch,
        last_commit: $last_commit,
        updated_at: $updated_at,
        summaries: $summaries
      }' >"$TMP_FILE"
    mv "$TMP_FILE" "$STATE_FILE"
    echo "$STATE_FILE"
    ;;
  read)
    if [ ! -f "$STATE_FILE" ]; then
      echo "Error: checkpoint not found: $STATE_FILE" >&2
      exit 1
    fi
    cat "$STATE_FILE"
    ;;
  resume)
    if [ ! -f "$STATE_FILE" ]; then
      echo "Error: checkpoint not found: $STATE_FILE" >&2
      exit 1
    fi
    jq -r '[.phase, (.iteration | tostring), .branch, .last_commit] | @tsv' "$STATE_FILE"
    ;;
  *)
    usage
    ;;
esac
