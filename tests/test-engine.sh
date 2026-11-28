#!/usr/bin/env bash
# Tests for engine.sh using stub claude/agy binaries (no real model calls).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

ENGINE="$LOOPKIT_DIR/engine.sh"
cd "$T" || exit 1
echo "say hi" >prompt.md
export LOOP_LOG_DIR="$T/logs"

# Stubs record their argv and behave according to STUB_<ENGINE>_MODE:
#   ok | quota | 429once | 429always | overloaded1 | answertext | answertextfail | fail | json | jsonquota | jsoncache
# sleep is stubbed (records the delay, returns at once) so retry backoff is checked without waiting.
for e in claude agy; do
  stub "$e" "printf '%s\n' \"\$@\" >\"$T/$e.args\"
mode_var=STUB_$(echo "$e" | tr '[:lower:]' '[:upper:]')_MODE
case \"\${!mode_var:-ok}\" in
  ok) echo \"$e-ok\" ;;
  json) echo '{\"result\":\"hi\",\"total_cost_usd\":0.0123,\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}' ;;
  jsoncache) echo '{\"result\":\"hi\",\"total_cost_usd\":0.04,\"usage\":{\"input_tokens\":2,\"cache_creation_input_tokens\":9972,\"cache_read_input_tokens\":9443,\"output_tokens\":4}}' ;;
  quota) echo 'agy: starting' >&2; echo 'Error: RESOURCE_EXHAUSTED: Quota exceeded for quota metric generate_requests_per_day' >&2; exit 1 ;;
  429once) n=\$(cat \"$T/$e.count\" 2>/dev/null || echo 0); echo \$((n + 1)) >\"$T/$e.count\"
    if [ \"\$n\" -eq 0 ]; then echo 'Error: 429 Too Many Requests' >&2; exit 1; fi; echo \"$e-ok-after-retry\" ;;
  429always) echo 'Error: 429 Too Many Requests: rate limit exceeded, retry later' >&2; exit 1 ;;
  overloaded1) n=\$(cat \"$T/$e.count\" 2>/dev/null || echo 0); echo \$((n + 1)) >\"$T/$e.count\"
    if [ \"\$n\" -eq 0 ]; then echo 'Error: 503 Service Unavailable: model is overloaded' >&2; exit 1; fi; echo \"$e-ok\" ;;
  answertext) echo '# Review: the client ignores HTTP 429 (rate limit exceeded) and quota exceeded errors; usage limit reached is not handled. Capacity is fine.' ;;
  answertextfail) echo '# Review: retry on 429 / rate limit / quota exceeded is missing.'; echo 'boom: unrelated error' >&2; exit 3 ;;
  jsonquota) echo '{\"type\":\"result\",\"is_error\":true,\"result\":\"Claude AI usage limit reached, resets 5pm\"}'; exit 1 ;;
  fail) echo 'boom: unrelated error' >&2; exit 3 ;;
esac"
done

stub sleep "echo \"\$1\" >>\"$T/sleeps\""
reset() { rm -f "$T"/claude.args "$T"/agy.args "$T"/*.count "$T/sleeps" "$LOOP_LOG_DIR/traces.jsonl"; }
traces() { cat "$LOOP_LOG_DIR/traces.jsonl" 2>/dev/null; }
# Counts trace lines from the file itself (AUD-007: wc -l <<<"" is 1, so an empty trace passed).
trace_count() { if [ -f "$LOOP_LOG_DIR/traces.jsonl" ]; then wc -l <"$LOOP_LOG_DIR/traces.jsonl"; else echo 0; fi; }

echo "== argument validation"
"$ENGINE" >/dev/null 2>&1; expect_rc 2 $? "no arguments -> usage"
"$ENGINE" gpt default prompt.md >/dev/null 2>&1; expect_rc 2 $? "unknown engine rejected"
"$ENGINE" claude default prompt.md turbo >/dev/null 2>&1; expect_rc 2 $? "unknown tier rejected"
"$ENGINE" claude default missing.md >/dev/null 2>&1; expect_rc 2 $? "missing prompt file rejected"
OUTPUT_FORMAT=xml "$ENGINE" claude default prompt.md >/dev/null 2>&1; expect_rc 2 $? "bad OUTPUT_FORMAT rejected"

echo "== claude fast tier, success"
reset
out="$(LOOP_PHASE=test MAX_TURNS=3 MAX_BUDGET_USD=0.50 "$ENGINE" claude default prompt.md fast 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "claude ok"
expect_contains "$out" "claude-ok" "output passed through"
args="$(cat "$T/claude.args")"
expect_contains "$args" "sonnet" "fast tier uses sonnet"
expect_contains "$args" "say hi" "prompt text passed with -p"
expect_contains "$args" "--max-turns" "MAX_TURNS passed"
expect_contains "$args" "--max-budget-usd" "MAX_BUDGET_USD passed"
[ ! -f "$T/agy.args" ] && ok "no fallback call on success" || bad "agy called on success"
t="$(traces)"
[ "$(trace_count)" -eq 1 ] && ok "one trace line" || bad "trace lines: $(trace_count)"
expect_contains "$t" '"engine":"claude"' "trace engine"
expect_contains "$t" '"model":"sonnet"' "trace model"
expect_contains "$t" '"phase":"test"' "trace phase"
expect_contains "$t" '"fallback":false' "trace fallback=false"
expect_contains "$t" '"result":"ok"' "trace result ok"

echo "== agy high tier flags"
reset
out="$("$ENGINE" agy plan prompt.md high 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "agy ok"
args="$(cat "$T/agy.args")"
expect_contains "$args" "gemini-4-neon-high" "high tier uses gemini-4-neon-high"
expect_contains "$args" "--print-timeout" "PRINT_TIMEOUT passed"
expect_contains "$args" "--mode" "profile 'plan' becomes --mode"

echo "== quota exhausted on claude -> one fallback to agy at the same tier"
reset
out="$(STUB_CLAUDE_MODE=quota LOOP_PHASE=fb "$ENGINE" claude default prompt.md fast 2>"$T/err")"; rc=$?
expect_rc 0 "$rc" "fallback succeeds"
expect_contains "$out" "agy-ok" "fallback output returned"
expect_contains "$(cat "$T/err")" "falling back once to agy" "fallback announced on stderr"
expect_contains "$(cat "$T/agy.args")" "gemini-3.8-flash-medium" "fallback keeps fast tier"
t="$(traces)"
[ "$(trace_count)" -eq 2 ] && ok "two trace lines" || bad "trace lines: $(trace_count)"
expect_contains "$(sed -n 1p <<<"$t")" '"result":"error"' "primary traced as error"
expect_contains "$(sed -n 2p <<<"$t")" '"fallback":true' "fallback traced"
expect_contains "$(sed -n 2p <<<"$t")" '"engine":"agy"' "fallback engine traced"

echo "== both engines rate limited -> failure, no third attempt"
reset
STUB_CLAUDE_MODE=quota STUB_AGY_MODE=quota "$ENGINE" claude default prompt.md >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "fails when both are limited (exit $rc)" || bad "should fail"
[ "$(trace_count)" -eq 2 ] && ok "exactly one fallback" || bad "trace lines: $(trace_count)"

echo "== non-rate-limit error -> no fallback"
reset
STUB_CLAUDE_MODE=fail "$ENGINE" claude default prompt.md >/dev/null 2>&1; rc=$?
expect_rc 3 "$rc" "original exit code returned"
[ ! -f "$T/agy.args" ] && ok "agy not called" || bad "agy called on non-quota error"

echo "== JSON output: tokens and cost traced"
reset
STUB_CLAUDE_MODE=json OUTPUT_FORMAT=json "$ENGINE" claude default prompt.md >/dev/null 2>&1
t="$(traces)"
expect_contains "$t" '"tokens":15' "tokens summed"
expect_contains "$t" '"cache_tokens":null' "no cache tokens reported -> null"
expect_contains "$t" '"cost_usd":0.0123' "cost recorded"

echo "== AUD-010: cache tokens are counted"
reset
STUB_CLAUDE_MODE=jsoncache OUTPUT_FORMAT=json "$ENGINE" claude default prompt.md >/dev/null 2>&1
t="$(traces)"
expect_contains "$t" '"tokens":19421' "tokens = input + output + cache creation + cache reads (2+4+9972+9443)"
expect_contains "$t" '"cache_tokens":19415' "cache_tokens recorded separately"

echo "== claude always runs with --permission-mode auto (headless runs never depend on settings)"
has_auto() { grep -A1 -x -- '--permission-mode' "$T/claude.args" 2>/dev/null | grep -qx auto; }
reset
"$ENGINE" claude default prompt.md high >/dev/null 2>&1
has_auto && ok "author/default call passes --permission-mode auto" || bad "claude call lacks --permission-mode auto: $(tr '\n' ' ' <"$T/claude.args")"
reset
printf '{}' >"$T/profile.json"
"$ENGINE" claude "$T/profile.json" prompt.md fast >/dev/null 2>&1
has_auto && ok "call with a settings profile still passes --permission-mode auto" || bad "profile call lacks --permission-mode auto"
reset
LOOP_AUTHOR_ENGINE=agy LOOP_PHASE=review "$ENGINE" claude default prompt.md high >/dev/null 2>&1
has_auto && ok "reviewer call passes --permission-mode auto" || bad "reviewer call lacks --permission-mode auto"
reset
STUB_AGY_MODE=quota "$ENGINE" agy default prompt.md high >/dev/null 2>&1
has_auto && ok "fallback-to-claude call passes --permission-mode auto" || bad "fallback call lacks --permission-mode auto"
[ "$(grep -cx -- '--permission-mode' "$T/claude.args")" -eq 1 ] && ok "flag passed exactly once" || bad "flag count: $(grep -cx -- '--permission-mode' "$T/claude.args")"
reset
"$ENGINE" agy default prompt.md high >/dev/null 2>&1
grep -qx -- '--permission-mode' "$T/agy.args" && bad "agy got a claude-only flag" || ok "agy is not given --permission-mode"

echo "== quota fallback never makes the author review its own work"
reset
printf 'NTFY_URL=http://ntfy.invalid/loop\n' >"$T/notify.env"; chmod 600 "$T/notify.env"
stub curl "printf '%s\\n' \"\$@\" >>\"$T/curl.args\"; exit 0"
out="$(LOOP_NOTIFY_ENV="$T/notify.env" LOOP_AUTHOR_ENGINE=claude LOOP_PHASE=review STUB_AGY_MODE=quota "$ENGINE" agy default prompt.md high 2>"$T/err")"; rc=$?
expect_rc 75 "$rc" "stops (exit 75) instead of falling back to the author"
[ ! -f "$T/claude.args" ] && ok "the author engine (claude) was never called" || bad "claude was called to review its own work"
expect_contains "$(cat "$T/err")" "would make claude (the author) review its own work" "says why it stopped"
expect_contains "$(cat "$T/curl.args" 2>/dev/null)" "would make claude (the author) review its own work" "notified the human"
[ "$(trace_count)" -eq 2 ] && ok "primary call + stop record traced" || bad "trace lines: $(trace_count)"
t="$(traces)"
expect_contains "$t" '"error":"Error: RESOURCE_EXHAUSTED: Quota exceeded for quota metric generate_requests_per_day"' "trace has the exact error line"
expect_contains "$t" '"error_kind":"quota"' "trace marks it as quota exhaustion"
expect_contains "$t" '"result":"stopped"' "trace records the stop"
expect_contains "$(cat "$T/curl.args" 2>/dev/null)" "Error: RESOURCE_EXHAUSTED: Quota exceeded for quota metric generate_requests_per_day" "notification has the exact error line"
expect_contains "$(cat "$T/err")" "Error: RESOURCE_EXHAUSTED: Quota exceeded" "stderr has the exact error line"
[ ! -f "$T/sleeps" ] && ok "quota exhaustion is not retried" || bad "quota was retried: $(cat "$T/sleeps")"
reset; rm -f "$T/curl.args"
out="$(LOOP_AUTHOR_ENGINE=agy STUB_CLAUDE_MODE=quota "$ENGINE" claude default prompt.md high 2>/dev/null)"; rc=$?
expect_rc 75 "$rc" "same the other way round (author agy, reviewer claude)"
[ ! -f "$T/agy.args" ] && ok "agy (the author) never called" || bad "agy called"
reset
out="$(LOOP_AUTHOR_ENGINE=claude STUB_CLAUDE_MODE=quota "$ENGINE" claude default prompt.md high 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "fallback still allowed when it does not switch to the author (author writing, falls back to agy)"
expect_contains "$out" "agy-ok" "fallback to the non-author engine works"
reset
LOOP_AUTHOR_ENGINE=gpt "$ENGINE" agy default prompt.md >/dev/null 2>&1; expect_rc 2 $? "unknown LOOP_AUTHOR_ENGINE rejected"

echo "== quota words in the model's answer never count (only the error channel does)"
reset
out="$(STUB_AGY_MODE=answertext "$ENGINE" agy default prompt.md high 2>"$T/err")"; rc=$?
expect_rc 0 "$rc" "answer mentioning 429 / rate limit / quota: success"
expect_contains "$out" "ignores HTTP 429" "answer passed through"
[ ! -f "$T/claude.args" ] && ok "no fallback on answer text" || bad "fell back because of the answer text"
[ ! -f "$T/sleeps" ] && ok "no retry on answer text" || bad "retried because of the answer text"
reset
out="$(STUB_AGY_MODE=answertextfail "$ENGINE" agy default prompt.md high 2>"$T/err")"; rc=$?
expect_rc 3 "$rc" "failing run whose answer mentions quota: plain error, its own exit code"
[ ! -f "$T/claude.args" ] && ok "no fallback when only stdout mentions quota" || bad "stdout text triggered the fallback"
expect_contains "$(traces)" '"error":"boom: unrelated error"' "trace has the real error line"
expect_contains "$(traces)" '"error_kind":"other"' "classified as other"
reset
out="$(LOOP_NOTIFY_ENV="$T/notify.env" LOOP_AUTHOR_ENGINE=claude STUB_AGY_MODE=answertextfail "$ENGINE" agy default prompt.md high 2>/dev/null)"; rc=$?
expect_rc 3 "$rc" "no self-review stop (75) from answer text"

echo "== transient rate limits retry with backoff, then succeed"
reset
out="$(STUB_AGY_MODE=429once "$ENGINE" agy default prompt.md high 2>"$T/err")"; rc=$?
expect_rc 0 "$rc" "429 then success: succeeds"
expect_contains "$out" "agy-ok-after-retry" "output of the retried call"
[ "$(cat "$T/sleeps" 2>/dev/null)" = 30 ] && ok "waited 30s before the retry" || bad "sleeps: $(tr '\n' ' ' <"$T/sleeps" 2>/dev/null)"
[ ! -f "$T/claude.args" ] && ok "no fallback for a transient 429" || bad "fell back on a transient 429"
expect_contains "$(cat "$T/err")" "Error: 429 Too Many Requests" "retry message names the error"
[ "$(trace_count)" -eq 2 ] && ok "both attempts traced" || bad "trace lines: $(trace_count)"
expect_contains "$(traces)" '"error_kind":"transient"' "first attempt marked transient"
expect_contains "$(sed -n 2p "$LOOP_LOG_DIR/traces.jsonl")" '"attempt":2' "second attempt numbered"
reset
out="$(STUB_CLAUDE_MODE=overloaded1 "$ENGINE" claude default prompt.md high 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "503 overloaded then success: succeeds"
[ ! -f "$T/agy.args" ] && ok "no fallback for overloaded" || bad "fell back on overloaded"
reset
out="$(LOOP_AUTHOR_ENGINE=claude STUB_AGY_MODE=429always "$ENGINE" agy default prompt.md high 2>"$T/err")"; rc=$?
expect_rc 1 "$rc" "429 every time: gives up with the engine's exit code"
[ "$(tr '\n' ' ' <"$T/sleeps")" = "30 60 120 " ] && ok "backoff 30s, 60s, 120s" || bad "sleeps: $(tr '\n' ' ' <"$T/sleeps")"
[ ! -f "$T/claude.args" ] && ok "transient errors never trigger the fallback" || bad "fell back on transient errors"
[ "$(trace_count)" -eq 4 ] && ok "4 attempts traced" || bad "trace lines: $(trace_count)"
expect_contains "$(cat "$T/err")" "Error: 429 Too Many Requests: rate limit exceeded, retry later" "gives up with the exact error line"
reset
out="$(LOOP_RETRY_DELAYS="1" STUB_AGY_MODE=429always "$ENGINE" agy default prompt.md high 2>/dev/null)"
[ "$(cat "$T/sleeps")" = 1 ] && [ "$(trace_count)" -eq 2 ] && ok "LOOP_RETRY_DELAYS sets the backoff" || bad "LOOP_RETRY_DELAYS ignored"
LOOP_RETRY_DELAYS="soon" "$ENGINE" agy default prompt.md >/dev/null 2>&1; expect_rc 2 $? "bad LOOP_RETRY_DELAYS rejected"

echo "== structured (JSON) error is part of the error channel"
reset
out="$(OUTPUT_FORMAT=json STUB_CLAUDE_MODE=jsonquota "$ENGINE" claude default prompt.md high 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "is_error usage limit in JSON -> quota -> fallback"
[ -f "$T/agy.args" ] && ok "fell back to agy" || bad "no fallback on structured quota error"
expect_contains "$(traces)" '"error":"Claude AI usage limit reached, resets 5pm"' "structured error line traced"

finish
