#!/usr/bin/env bash
# Tests for post-edit-lint.sh (lint level 1: after each edit) with real ruff.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

HOOK="$LOOPKIT_DIR/post-edit-lint.sh"
command -v ruff >/dev/null 2>&1 || PATH="$PATH:$HOME/.local/bin"
command -v ruff >/dev/null 2>&1 || skip_test "ruff not installed"
cd "$T" || exit 1

printf 'x=1\ny  =  [1,2 ,3]\n' >a.py
cp a.py b.py
printf 'x=1\n' >notes.txt

echo "== Claude Code payload"
jq -n --arg cwd "$T" '{tool_name:"Edit", tool_input:{file_path:"a.py"}, cwd:$cwd}' | "$HOOK" >"$T/out" 2>"$T/err"; rc=$?
expect_rc 0 "$rc" "never blocks (exit 0)"
expect_contains "$(cat a.py)" "x = 1" "file formatted by ruff format"
expect_contains "$(cat a.py)" "y = [1, 2, 3]" "list formatted"
[ ! -s "$T/out" ] && ok "no stdout for Claude" || bad "unexpected stdout"

printf 'import os\n\n\ndef f(a):\n    return undefined_name\n' >c.py
jq -n --arg cwd "$T" '{tool_name:"Write", tool_input:{file_path:"c.py"}, cwd:$cwd}' | "$HOOK" >/dev/null 2>"$T/err"
expect_contains "$(cat "$T/err")" "F821" "remaining issue (undefined name) reported on stderr"
[ "$(wc -l <"$T/err")" -le 20 ] && ok "stderr capped at 20 lines" || bad "stderr too long"

echo "== agy payload"
out="$(jq -n --arg cwd "$T" '{toolCall:{name:"write_to_file", args:{TargetFile:"b.py"}}, cwd:$cwd}' | "$HOOK")"
expect_rc 0 $? "agy exit 0"
[ "$out" = "{}" ] && ok "agy stdout is {}" || bad "agy stdout: $out"
expect_contains "$(cat b.py)" "x = 1" "agy-edited file formatted"

echo "== read-only tools never reformat (agy matcher can be \"*\")"
printf 'x=1\n' >r.py
jq -n --arg cwd "$T" '{toolCall:{name:"view_file", args:{AbsolutePath:"r.py"}}, cwd:$cwd}' | "$HOOK" >/dev/null
jq -n --arg cwd "$T" '{tool_name:"Read", tool_input:{file_path:"r.py"}, cwd:$cwd}' | "$HOOK" >/dev/null 2>&1
[ "$(cat r.py)" = "x=1" ] && ok "file only read is untouched" || bad "read-only tool reformatted file"
jq -n --arg cwd "$T" '{toolCall:{name:"some_future_write_tool", args:{AbsolutePath:"r.py"}}, cwd:$cwd}' | "$HOOK" >/dev/null
expect_contains "$(cat r.py)" "x = 1" "unknown (write) tool still triggers lint"

echo "== non-Python and missing files are ignored"
jq -n --arg cwd "$T" '{tool_name:"Edit", tool_input:{file_path:"notes.txt"}, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "non-.py ignored"
[ "$(cat notes.txt)" = "x=1" ] && ok "non-.py untouched" || bad "non-.py changed"
jq -n --arg cwd "$T" '{tool_name:"Edit", tool_input:{file_path:"gone.py"}, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "missing file ignored"

finish
