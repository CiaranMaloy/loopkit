#!/usr/bin/env bash
# Tests for stop-check.sh (lint level 2: end of each turn) with real ruff/mypy/pytest.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

HOOK="$LOOPKIT_DIR/stop-check.sh"
PATH="$PATH:$HOME/.local/bin"
for t in ruff mypy pytest; do command -v "$t" >/dev/null 2>&1 || skip_test "$t not installed"; done
R="$T/repo"
mkdir -p "$R" && cd "$R" || exit 1
git init -q -b claude/x .
claude_payload() { jq -n --arg cwd "$R" --argjson a "${1:-false}" '{stop_hook_active:$a, cwd:$cwd}'; }
agy_payload() { jq -n --arg cwd "$R" --argjson a "${1:-false}" '{continuationActive:$a, terminationReason:"NO_TOOL_CALL", cwd:$cwd}'; }

echo "== nothing changed"
claude_payload | "$HOOK"; expect_rc 0 $? "clean tree passes"
[ "$(agy_payload | "$HOOK")" = "{}" ] && ok "agy clean tree -> {}" || bad "agy clean tree"

echo "== failing changed file"
printf 'import os\ndef f(x):\n    return x\n' >bad.py
claude_payload | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "Claude: lint/type failure blocks stop (exit 2)"
[ "$(wc -l <"$T/err")" -le 20 ] && ok "output capped at 20 lines" || bad "output too long"
out="$(agy_payload | "$HOOK")"
[ "$(jq -r .decision <<<"$out")" = continue ] && ok "agy: decision=continue" || bad "agy: $out"
[ "$(jq -r '.reason | split("\n") | length' <<<"$out")" -le 21 ] && ok "agy reason capped" || bad "agy reason too long"

echo "== loop guards"
claude_payload true | "$HOOK"; expect_rc 0 $? "stop_hook_active=true never blocks again"
[ "$(agy_payload true | "$HOOK")" = "{}" ] && ok "continuationActive=true -> {}" || bad "agy loop guard"

echo "== fixed file passes; failing changed test is reported"
printf 'def f(x: int) -> int:\n    return x\n' >bad.py
claude_payload | "$HOOK"; expect_rc 0 $? "typed, clean file passes"
printf 'def test_one() -> None:\n    assert 1 == 2\n' >test_one.py
claude_payload | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "failing changed test blocks stop"
expect_contains "$(cat "$T/err")" "test_one" "failing test named"

echo "== outside a git repo"
mkdir -p "$T/plain"
jq -n --arg cwd "$T/plain" '{stop_hook_active:false, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "non-git dir passes"

finish
