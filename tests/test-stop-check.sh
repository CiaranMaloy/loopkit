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

echo "== AUD-007: output with 40+ errors is cut to 20 lines"
for i in $(seq 1 40); do printf 'v%s = undefined_%s\n' "$i" "$i"; done >many.py
raw="$(ruff check --no-cache many.py 2>&1 | wc -l)"
[ "$raw" -ge 30 ] && ok "fixture makes ruff print $raw lines (>= 30)" || bad "fixture too small: $raw lines"
claude_payload | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "40 errors block stop"
n="$(wc -l <"$T/err")"
[ "$n" -eq 20 ] && ok "Claude: stderr is exactly 20 lines" || bad "Claude: stderr has $n lines, want 20"
n="$(agy_payload | "$HOOK" | jq -r '.reason | rtrimstr("\n") | split("\n") | length')"
[ "$n" -eq 20 ] && ok "agy: reason is exactly 20 lines" || bad "agy: reason has $n lines, want 20"
rm -f many.py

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

echo "== AUD-011: staged and committed-but-not-pushed Python files are checked too"
R2="$T/repo2"
git init -q --bare "$T/origin2.git"
git init -q -b main "$R2"
G2=(-C "$R2" -c user.name=t -c user.email=t@t)
printf 'def ok(x: int) -> int:\n    return x\n' >"$R2/good.py"
git "${G2[@]}" add good.py && git "${G2[@]}" commit -qm base
git "${G2[@]}" remote add origin "$T/origin2.git"
git "${G2[@]}" push -q --no-verify origin main 2>/dev/null
git "${G2[@]}" checkout -qb feature
p2() { jq -n --arg cwd "$R2" '{stop_hook_active:false, cwd:$cwd}'; }
p2 | "$HOOK" 2>/dev/null; expect_rc 0 $? "pushed clean base passes"
printf 'import os\ndef staged(x):\n    return x\n' >"$R2/staged.py"
git "${G2[@]}" add staged.py
p2 | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "a staged failing file blocks stop"
expect_contains "$(cat "$T/err")" "staged.py" "staged file named"
git "${G2[@]}" commit -qm wip --no-verify
[ -z "$(git -C "$R2" status --porcelain)" ] && ok "tree is clean after the commit" || bad "tree not clean"
p2 | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "a committed but not pushed failing file blocks stop (no upstream: compared with origin/main)"
expect_contains "$(cat "$T/err")" "staged.py" "committed file named"
git "${G2[@]}" push -q --no-verify -u origin feature 2>/dev/null
printf 'def staged(x: int) -> int:\n    return x\n' >"$R2/staged.py"
git "${G2[@]}" commit -qam fix --no-verify
printf 'def later(y):\n    return y\n' >"$R2/later.py"
git "${G2[@]}" add later.py && git "${G2[@]}" commit -qm later --no-verify
p2 | "$HOOK" 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "with an upstream: unpushed commits are checked"
expect_contains "$(cat "$T/err")" "later.py" "unpushed file named"
expect_not_contains "$(cat "$T/err")" "good.py" "files already on the upstream are not rechecked"

echo "== outside a git repo"
mkdir -p "$T/plain"
jq -n --arg cwd "$T/plain" '{stop_hook_active:false, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "non-git dir passes"

finish
