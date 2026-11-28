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
# AUD-007: a fixture with 40 undefined names gives far more than 20 lines, so the cap is really tested.
for i in $(seq 1 40); do printf 'v%s = undefined_%s\n' "$i" "$i"; done >many.py
raw="$(ruff check --no-cache --output-format concise many.py 2>&1 | wc -l)"
[ "$raw" -ge 30 ] && ok "fixture makes ruff print $raw lines (>= 30)" || bad "fixture too small: $raw lines"
jq -n --arg cwd "$T" '{tool_name:"Write", tool_input:{file_path:"many.py"}, cwd:$cwd}' | "$HOOK" >/dev/null 2>"$T/err"
n="$(wc -l <"$T/err")"
[ "$n" -eq 20 ] && ok "40 errors: stderr is exactly 20 lines" || bad "40 errors: stderr has $n lines, want 20"

echo "== agy payload"
out="$(jq -n --arg cwd "$T" '{toolCall:{name:"write_to_file", args:{TargetFile:"b.py"}}, cwd:$cwd}' | "$HOOK")"
expect_rc 0 $? "agy exit 0"
[ "$out" = "{}" ] && ok "agy stdout is {}" || bad "agy stdout: $out"
expect_contains "$(cat b.py)" "x = 1" "agy-edited file formatted"

echo "== AUD-005: lint runs only after edits, never after reads (agy matcher can be \"*\")"
for tool in view_file read_file read_many_files list_directory grep_search run_command run_shell_command; do
  printf 'x=1\n' >r.py
  jq -n --arg cwd "$T" --arg t "$tool" '{toolCall:{name:$t, args:{AbsolutePath:"r.py", Path:"r.py", file_path:"r.py"}}, cwd:$cwd}' | "$HOOK" >/dev/null
  [ "$(cat r.py)" = "x=1" ] && ok "agy $tool leaves the file untouched" || bad "agy $tool reformatted the file"
done
printf 'x=1\n' >r.py
jq -n --arg cwd "$T" '{tool_name:"Read", tool_input:{file_path:"r.py"}, cwd:$cwd}' | "$HOOK" >/dev/null 2>&1
[ "$(cat r.py)" = "x=1" ] && ok "Claude Read leaves the file untouched" || bad "Claude Read reformatted the file"
for tool in edit_file write_file write_to_file replace_file_content; do
  printf 'x=1\n' >w.py
  jq -n --arg cwd "$T" --arg t "$tool" '{toolCall:{name:$t, args:{TargetFile:"w.py"}}, cwd:$cwd}' | "$HOOK" >/dev/null
  expect_contains "$(cat w.py)" "x = 1" "agy $tool triggers lint"
done
printf 'x=1\n' >w.py
jq -n --arg cwd "$T" '{toolCall:{name:"write_file", args:{file_path:"w.py", content:"x=1"}}, cwd:$cwd}' | "$HOOK" >/dev/null
expect_contains "$(cat w.py)" "x = 1" "agy write_file with file_path triggers lint"
printf 'x=1\n' >r.py
jq -n --arg cwd "$T" '{toolCall:{name:"some_future_tool", args:{AbsolutePath:"r.py"}}, cwd:$cwd}' | "$HOOK" >/dev/null
[ "$(cat r.py)" = "x=1" ] && ok "unknown tool with only a path (a read) does not lint" || bad "unknown read-like tool reformatted the file"
jq -n --arg cwd "$T" '{toolCall:{name:"some_future_write_tool", args:{AbsolutePath:"r.py", CodeContent:"x=1"}}, cwd:$cwd}' | "$HOOK" >/dev/null
expect_contains "$(cat r.py)" "x = 1" "unknown tool that carries new content still triggers lint"

echo "== non-Python and missing files are ignored"
jq -n --arg cwd "$T" '{tool_name:"Edit", tool_input:{file_path:"notes.txt"}, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "non-.py ignored"
[ "$(cat notes.txt)" = "x=1" ] && ok "non-.py untouched" || bad "non-.py changed"
jq -n --arg cwd "$T" '{tool_name:"Edit", tool_input:{file_path:"gone.py"}, cwd:$cwd}' | "$HOOK"; expect_rc 0 $? "missing file ignored"

finish
