#!/usr/bin/env bash
# Unified runner for claude and agy headless prompts with model tiers (high|fast),
# retries for transient rate limits, one fallback on real quota exhaustion (from the engine's
# error channel only, never the model's answer), per-run spend/turn caps, and JSONL trace logging to .loop/traces.jsonl.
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
  echo "           LOOP_RETRY_DELAYS='30 60 120' (seconds between retries of transient rate limits)," >&2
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
LOOP_RETRY_DELAYS="${LOOP_RETRY_DELAYS:-30 60 120}"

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

if ! [[ "$LOOP_RETRY_DELAYS" =~ ^[0-9]+([[:space:]]+[0-9]+)*$ ]]; then
  echo "Error: LOOP_RETRY_DELAYS must be whole seconds separated by spaces (got '$LOOP_RETRY_DELAYS')" >&2
  exit 2
fi
read -r -a RETRY_DELAYS <<<"$LOOP_RETRY_DELAYS"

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

# Errors are classified ONLY from the engine's error channel: a non-zero exit code plus its
# stderr, or (OUTPUT_FORMAT=json) a structured error object on stdout. Plain stdout is the
# model's answer and may quote "rate limit", "429" or "quota" from the code under review; it is
# never read here.
QUOTA_RE='quota[[:space:]_-]*(exceeded|exhausted|limit)|insufficient[[:space:]_-]*quota|usage[[:space:]_-]*limit|hit your limit|limit reached|credit balance|out of credits|daily limit'
TRANSIENT_RE='(^|[^0-9])(429|503|529)([^0-9]|$)|too many requests|rate[[:space:]_-]*limit|resource[[:space:]_-]*exhausted|overloaded|service unavailable|temporarily unavailable|try again later'

# error_channel <rc> <stdout> <stderr>: prints the text to classify (empty when the call succeeded).
error_channel() {
  local rc="$1" out="$2" err="$3" structured=""
  if [ "$OUTPUT_FORMAT" = json ] && [ -s "$out" ]; then
    structured="$(jq -r 'select(type == "object" and (.is_error == true or has("error")))
      | (.error.message? // (.error | strings)? // .result // .subtype // "error") | tostring' "$out" 2>/dev/null || true)"
  fi
  [ "$rc" -ne 0 ] || [ -n "$structured" ] || return 0
  [ -n "$structured" ] && printf '%s\n' "$structured"
  cat "$err"
}

# classify <rc> <stdout> <stderr>: sets ERR_KIND (none|quota|transient|other) and ERR_LINE
# (the exact line that decided it, or the last stderr line for "other"; max 300 chars).
classify() {
  local text
  text="$(error_channel "$@")"
  ERR_KIND=none
  ERR_LINE=""
  [ -n "$text" ] || { [ "$1" -eq 0 ] && return 0; }
  if ERR_LINE="$(grep -iE -m 1 "$QUOTA_RE" <<<"$text")"; then
    ERR_KIND=quota
  elif ERR_LINE="$(grep -iE -m 1 "$TRANSIENT_RE" <<<"$text")"; then
    ERR_KIND=transient
  else
    ERR_KIND=other
    ERR_LINE="$(grep -v '^[[:space:]]*$' <<<"$text" | tail -n 1 || true)"
    [ -n "$ERR_LINE" ] || ERR_LINE="exit code $1, no error output"
  fi
  ERR_LINE="${ERR_LINE:0:300}"
}

log_trace() {  # <engine> <model> <fallback> <rc> <duration_s> <stdout> [attempt] [result]
  local engine="$1"
  local model="$2"
  local fallback="$3"
  local rc="$4"
  local duration_s="$5"
  local out_file="$6"
  local attempt="${7:-1}"
  local result="${8:-ok}"
  [ "$rc" -ne 0 ] && [ "$result" = ok ] && result="error"
  [ "$ERR_KIND" != none ] && [ "$result" = ok ] && result="error"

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
    --argjson attempt "$attempt" \
    --arg error_kind "$ERR_KIND" \
    --arg error "$ERR_LINE" \
    '{ts: $ts, phase: $phase, engine: $engine, model: $model, tier: $tier, primary_engine: $primary, fallback: $fallback, profile: $profile, duration_s: $duration_s, exit_code: $exit_code, tokens: $tokens, cache_tokens: $cache_tokens, cost_usd: $cost_usd, result: $result, attempt: $attempt, error_kind: (if $error_kind == "none" then null else $error_kind end), error: (if $error == "" then null else $error end)}' \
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
ERR_KIND=none
ERR_LINE=""

# call_with_retries <engine> <model> <fallback:true|false> <tag>: runs one engine, retrying
# transient rate limits (429 / 503 / overloaded) after each delay in LOOP_RETRY_DELAYS. Every
# attempt is traced. Sets RC, ERR_KIND, ERR_LINE, OUT, ERR.
call_with_retries() {
  local engine="$1" model="$2" fallback="$3" tag="$4" attempt=1 start
  OUT="$TMP_DIR/$tag.out"
  ERR="$TMP_DIR/$tag.err"
  while :; do
    start="$(date +%s)"
    set +e
    run_engine "$engine" "$model" "$PROFILE" "$PROMPT_FILE" "$OUT" "$ERR"
    RC=$?
    set -e
    classify "$RC" "$OUT" "$ERR"
    log_trace "$engine" "$model" "$fallback" "$RC" "$(( $(date +%s) - start ))" "$OUT" "$attempt"
    if [ "$ERR_KIND" = transient ] && [ "$attempt" -le "${#RETRY_DELAYS[@]}" ]; then
      local d="${RETRY_DELAYS[$((attempt - 1))]}"
      echo "[$(date -Is)] loopkit/engine.sh: $engine ($model) transient error, retry $attempt/${#RETRY_DELAYS[@]} in ${d}s: $ERR_LINE" >&2
      sleep "$d"
      attempt=$((attempt + 1))
      continue
    fi
    return 0
  done
}

finish_call() {  # print the call's output and exit with its code
  [ "$RC" -eq 0 ] || cat "$ERR" >&2
  cat "$OUT"
  exit "$RC"
}

PRIMARY_MODEL="$(resolve_model "$PRIMARY_ENGINE" "$TIER")"
call_with_retries "$PRIMARY_ENGINE" "$PRIMARY_MODEL" false primary

case "$ERR_KIND" in
  none) cat "$OUT"; exit 0 ;;
  transient)
    echo "[$(date -Is)] loopkit/engine.sh: $PRIMARY_ENGINE ($PRIMARY_MODEL) still rate-limited after ${#RETRY_DELAYS[@]} retries; giving up (no fallback for transient errors): $ERR_LINE" >&2
    finish_call ;;
  other) finish_call ;;
esac

# Real quota exhaustion: fall back once to the other engine at the same tier, unless that
# engine is the author of the work being reviewed (cross-model rule).
FALLBACK_ENGINE="$(other_engine "$PRIMARY_ENGINE")"
FALLBACK_MODEL="$(resolve_model "$FALLBACK_ENGINE" "$TIER")"
QUOTA_LINE="$ERR_LINE"
if [ -n "$LOOP_AUTHOR_ENGINE" ] && [ "$FALLBACK_ENGINE" = "$LOOP_AUTHOR_ENGINE" ]; then
  MSG="[loop ${LOOP_PHASE}] $PRIMARY_ENGINE ($PRIMARY_MODEL) quota exhausted; falling back would make $FALLBACK_ENGINE (the author) review its own work, so the run stopped. Retry when $PRIMARY_ENGINE's quota resets. Error: $QUOTA_LINE"
  echo "[$(date -Is)] loopkit/engine.sh: $MSG" >&2
  log_trace "$FALLBACK_ENGINE" "$FALLBACK_MODEL" false 75 0 /dev/null 1 stopped
  "$(dirname "${BASH_SOURCE[0]}")/notify.sh" "$MSG" >/dev/null 2>&1 || echo "loopkit/engine.sh: notify.sh failed; tell the human." >&2
  exit 75
fi
echo "[$(date -Is)] loopkit/engine.sh: $PRIMARY_ENGINE ($PRIMARY_MODEL) quota exhausted (rc=$RC: $QUOTA_LINE); falling back once to $FALLBACK_ENGINE ($FALLBACK_MODEL)" >&2
call_with_retries "$FALLBACK_ENGINE" "$FALLBACK_MODEL" true fallback
finish_call
