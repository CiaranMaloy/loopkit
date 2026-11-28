#!/usr/bin/env bash
# Unified runner for claude and agy headless prompts with model tiers (high|fast),
# automatic quota fallback, per-run spend/turn caps, and JSONL trace logging to .loop/traces.jsonl.
# Cross-model rule: with LOOP_AUTHOR_ENGINE=<claude|agy> (review.sh sets it), a quota fallback
# that would switch to the author engine stops instead (exit 75) and notifies the human, so the
# author never reviews, audits or triages its own work.
# Every run starts with loopkit/prune.sh (keeps the last 3 .loop/runs and 2 loopkit-audit folders).
# Usage: loopkit/engine.sh <claude|agy> <profile> <prompt-file> [high|fast]
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"

usage() {
  echo "Usage: $0 <claude|agy> <profile> <prompt-file> [high|fast]" >&2
  echo "  profile: 'default' | '-' | settings JSON path | (agy: auto|plan|accept-edits)" >&2
  echo "  tier:    'high' (default: opus / gemini-4-neon-high) | 'fast' (sonnet / gemini-3.8-flash-medium)" >&2
  echo "  env:     OUTPUT_FORMAT=text|json, LOOP_PHASE=unknown, LOOP_LOG_DIR=.loop," >&2
  echo "           MAX_TURNS='', MAX_BUDGET_USD='', PRINT_TIMEOUT='15m', LOOP_AUTHOR_ENGINE=''," >&2
  echo "           CLAUDE_HIGH_MODEL, CLAUDE_FAST_MODEL, AGY_HIGH_MODEL, AGY_FAST_MODEL" >&2
  exit 2
}

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  usage
fi

PRIMARY_ENGINE="$1"
PROFILE="$2"
PROMPT_FILE="$3"
TIER="${4:-${LOOP_TIER:-high}}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-text}"
LOOP_PHASE="${LOOP_PHASE:-unknown}"
LOOP_LOG_DIR="${LOOP_LOG_DIR:-.loop}"
MAX_TURNS="${MAX_TURNS:-}"
MAX_BUDGET_USD="${MAX_BUDGET_USD:-}"
PRINT_TIMEOUT="${PRINT_TIMEOUT:-15m}"
LOOP_AUTHOR_ENGINE="${LOOP_AUTHOR_ENGINE:-}"

CLAUDE_HIGH_MODEL="${CLAUDE_HIGH_MODEL:-opus}"
CLAUDE_FAST_MODEL="${CLAUDE_FAST_MODEL:-sonnet}"
AGY_HIGH_MODEL="${AGY_HIGH_MODEL:-gemini-4-neon-high}"
AGY_FAST_MODEL="${AGY_FAST_MODEL:-gemini-3.8-flash-medium}"

case "$PRIMARY_ENGINE" in
  claude|agy) ;;
  *)
    echo "Error: engine must be 'claude' or 'agy' (got '$PRIMARY_ENGINE')" >&2
    exit 2
    ;;
esac

case "$TIER" in
  high|fast) ;;
  *)
    echo "Error: tier must be 'high' or 'fast' (got '$TIER')" >&2
    exit 2
    ;;
esac

case "$OUTPUT_FORMAT" in
  text|json) ;;
  *)
    echo "Error: OUTPUT_FORMAT must be 'text' or 'json' (got '$OUTPUT_FORMAT')" >&2
    exit 2
    ;;
esac

case "$LOOP_AUTHOR_ENGINE" in
  ''|claude|agy) ;;
  *)
    echo "Error: LOOP_AUTHOR_ENGINE must be 'claude', 'agy' or empty (got '$LOOP_AUTHOR_ENGINE')" >&2
    exit 2
    ;;
esac

if [ ! -f "$PROMPT_FILE" ] || [ ! -r "$PROMPT_FILE" ]; then
  echo "Error: prompt file not readable: $PROMPT_FILE" >&2
  exit 2
fi

# Prune old run output first. A pruning problem never stops the model call.
"$(dirname "${BASH_SOURCE[0]}")/prune.sh" >&2 || echo "loopkit/engine.sh: prune.sh failed (continuing)" >&2

mkdir -p "$LOOP_LOG_DIR"
TRACE_FILE="${LOOP_LOG_DIR}/traces.jsonl"

other_engine() {
  if [ "$1" = "claude" ]; then
    echo "agy"
  else
    echo "claude"
  fi
}

resolve_model() {
  local engine="$1"
  local tier="$2"
  if [ "$engine" = "claude" ]; then
    if [ "$tier" = "fast" ]; then
      echo "$CLAUDE_FAST_MODEL"
    else
      echo "$CLAUDE_HIGH_MODEL"
    fi
  else
    if [ "$tier" = "fast" ]; then
      echo "$AGY_FAST_MODEL"
    else
      echo "$AGY_HIGH_MODEL"
    fi
  fi
}

is_rate_limit_error() {
  local combined_file="$1"
  grep -qiE \
    'rate[[:space:]_-]*limit|usage[[:space:]_-]*limit|quota[[:space:]_-]*(exceeded|limit)|too many requests|http[[:space:]]*429|\b429\b|resource_exhausted|overloaded|capacity|hit your limit|credit balance|limit reached' \
    "$combined_file"
}

log_trace() {
  local engine="$1"
  local model="$2"
  local fallback="$3"
  local rc="$4"
  local duration_s="$5"
  local out_file="$6"
  local result="ok"
  [ "$rc" -ne 0 ] && result="error"

  local tokens="null"
  local cache_tokens="null"
  local cost_usd="null"
  if [ "$OUTPUT_FORMAT" = "json" ] && [ -s "$out_file" ] && jq -e . "$out_file" >/dev/null 2>&1; then
    # tokens = input + output + cache creation + cache reads; cache_tokens = the cache part alone.
    tokens="$(jq -r '(.usage // {}) | (.input_tokens // 0) + (.output_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0) | if . == 0 then null else . end' "$out_file" 2>/dev/null || echo null)"
    cache_tokens="$(jq -r '(.usage // {}) | (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0) | if . == 0 then null else . end' "$out_file" 2>/dev/null || echo null)"
    cost_usd="$(jq -r '.total_cost_usd // .cost_usd // null' "$out_file" 2>/dev/null || echo null)"
  fi

  jq -cn \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg phase "$LOOP_PHASE" \
    --arg engine "$engine" \
    --arg model "$model" \
    --arg tier "$TIER" \
    --arg primary "$PRIMARY_ENGINE" \
    --arg profile "$PROFILE" \
    --arg result "$result" \
    --argjson fallback "$fallback" \
    --argjson exit_code "$rc" \
    --argjson duration_s "$duration_s" \
    --argjson tokens "$tokens" \
    --argjson cache_tokens "$cache_tokens" \
    --argjson cost_usd "$cost_usd" \
    '{ts: $ts, phase: $phase, engine: $engine, model: $model, tier: $tier, primary_engine: $primary, fallback: $fallback, profile: $profile, duration_s: $duration_s, exit_code: $exit_code, tokens: $tokens, cache_tokens: $cache_tokens, cost_usd: $cost_usd, result: $result}' \
    >>"$TRACE_FILE"
}

run_engine() {
  local engine="$1"
  local model="$2"
  local profile="$3"
  local prompt_file="$4"
  local out_file="$5"
  local err_file="$6"
  local prompt_text
  prompt_text="$(cat "$prompt_file")"

  if [ "$engine" = "claude" ]; then
    # Always auto mode: headless runs never depend on ~/.claude/settings.json. Deny rules and
    # the repo's PreToolUse hook (protect-config.sh) still apply in auto mode.
    local -a cmd=(claude -p "$prompt_text" --model "$model" --permission-mode auto)
    [ "$OUTPUT_FORMAT" = "json" ] && cmd+=(--output-format json)
    [ -n "$MAX_TURNS" ] && cmd+=(--max-turns "$MAX_TURNS")
    [ -n "$MAX_BUDGET_USD" ] && cmd+=(--max-budget-usd "$MAX_BUDGET_USD")
    if [ -n "$profile" ] && [ "$profile" != "default" ] && [ "$profile" != "-" ]; then
      if [ -f "$profile" ]; then
        cmd+=(--settings "$profile")
      elif [ -f ".claude/profiles/${profile}.json" ]; then
        cmd+=(--settings ".claude/profiles/${profile}.json")
      fi
    fi
    "${cmd[@]}" >"$out_file" 2>"$err_file"
  else
    local -a cmd=(agy -p "$prompt_text" --model "$model" --output-format "$OUTPUT_FORMAT")
    [ -n "$PRINT_TIMEOUT" ] && cmd+=(--print-timeout "$PRINT_TIMEOUT")
    if [ -n "$profile" ] && [ "$profile" != "default" ] && [ "$profile" != "-" ]; then
      if [ -f "$profile" ]; then
        cmd+=(--settings "$profile")
      elif [ "$profile" = "auto" ] || [ "$profile" = "plan" ] || [ "$profile" = "accept-edits" ]; then
        cmd+=(--mode "$profile")
      fi
    fi
    "${cmd[@]}" >"$out_file" 2>"$err_file"
  fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

OUT_FILE="$TMP_DIR/stdout.txt"
ERR_FILE="$TMP_DIR/stderr.txt"
COMBINED_FILE="$TMP_DIR/combined.txt"
PRIMARY_MODEL="$(resolve_model "$PRIMARY_ENGINE" "$TIER")"

START_TS="$(date +%s)"
set +e
run_engine "$PRIMARY_ENGINE" "$PRIMARY_MODEL" "$PROFILE" "$PROMPT_FILE" "$OUT_FILE" "$ERR_FILE"
RC=$?
set -e
DUR=$(( $(date +%s) - START_TS ))

cat "$OUT_FILE" "$ERR_FILE" >"$COMBINED_FILE"
log_trace "$PRIMARY_ENGINE" "$PRIMARY_MODEL" false "$RC" "$DUR" "$OUT_FILE"

if [ "$RC" -eq 0 ] && ! is_rate_limit_error "$ERR_FILE"; then
  cat "$OUT_FILE"
  exit 0
fi

if is_rate_limit_error "$COMBINED_FILE"; then
  FALLBACK_ENGINE="$(other_engine "$PRIMARY_ENGINE")"
  FALLBACK_MODEL="$(resolve_model "$FALLBACK_ENGINE" "$TIER")"
  if [ -n "$LOOP_AUTHOR_ENGINE" ] && [ "$FALLBACK_ENGINE" = "$LOOP_AUTHOR_ENGINE" ]; then
    MSG="[loop ${LOOP_PHASE}] $PRIMARY_ENGINE ($PRIMARY_MODEL) hit its rate/usage limit; falling back would make $FALLBACK_ENGINE (the author) review its own work, so the run stopped. Retry when $PRIMARY_ENGINE's quota resets."
    echo "[$(date -Is)] loopkit/engine.sh: $MSG" >&2
    "$(dirname "${BASH_SOURCE[0]}")/notify.sh" "$MSG" >/dev/null 2>&1 || echo "loopkit/engine.sh: notify.sh failed; tell the human." >&2
    exit 75
  fi
  echo "[$(date -Is)] loopkit/engine.sh: $PRIMARY_ENGINE ($PRIMARY_MODEL) hit rate/usage limit (rc=$RC); falling back once to $FALLBACK_ENGINE ($FALLBACK_MODEL)" >&2

  OUT_FB="$TMP_DIR/stdout_fb.txt"
  ERR_FB="$TMP_DIR/stderr_fb.txt"
  START_FB="$(date +%s)"
  set +e
  run_engine "$FALLBACK_ENGINE" "$FALLBACK_MODEL" "$PROFILE" "$PROMPT_FILE" "$OUT_FB" "$ERR_FB"
  RC_FB=$?
  set -e
  DUR_FB=$(( $(date +%s) - START_FB ))
  log_trace "$FALLBACK_ENGINE" "$FALLBACK_MODEL" true "$RC_FB" "$DUR_FB" "$OUT_FB"

  if [ "$RC_FB" -eq 0 ]; then
    cat "$OUT_FB"
    exit 0
  else
    cat "$ERR_FB" >&2
    cat "$OUT_FB"
    exit "$RC_FB"
  fi
fi

cat "$ERR_FILE" >&2
cat "$OUT_FILE"
exit "$RC"
