#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $(MAKE) in fixture Makefiles
# Tests for review.sh (review, user audit, triage) with stub make, gh, claude and agy
# (no network, no model calls).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

REVIEW="$LOOPKIT_DIR/review.sh"
W="$T/repo"
mkdir -p "$W"
cd "$W" || exit 1
export LOOP_LOG_DIR="$T/logs" LOOP_RUNS_DIR="$W/.loop/runs"
RD="$LOOP_RUNS_DIR/run1"

stub make "echo \"make \$*\" >>\"$T/calls\"; echo 'tests ran'; exit \${STUB_MAKE_RC:-0}"
stub gh "echo \"gh \$*\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'pr view') if [ \"\$3\" = 99 ]; then echo '- bug: totals are wrong'; else cat \"$T/pr.json\"; fi ;;
  'pr diff') printf 'diff --git a/app.py b/app.py\n+print(1)\n' ;;
  'pr edit') cp \"\${@: -1}\" \"$T/body.md\" ;;
  'pr comment') echo 'unexpected comment' >>\"$T/calls\" ;;
esac"
# Model stubs print $STUB_OUT (a file) if set, else a short review.
for e in claude agy; do
  stub "$e" "echo \"$e \$*\" >>\"$T/calls\"; printf '%s' \"\$2\" >\"$T/$e.prompt\"
if [ -n \"\${STUB_OUT:-}\" ]; then cat \"\$STUB_OUT\"; else echo '# Review'; echo 'APPROVE by $e'; fi"
done

pr_json() { # pr_json <headRef> <title> [body]
  jq -n --arg h "$1" --arg t "$2" --arg b "${3:-}" '{number: 7, title: $t, body: $b, headRefName: $h, baseRefName: "staging",
    author: {login: "crabby-maloy"}, commits: [{messageHeadline: $t, messageBody: ""}]}' >"$T/pr.json"
}
reset() { rm -f "$T/calls" "$T"/*.prompt "$T/body.md"; unset STUB_OUT; }
calls() { cat "$T/calls" 2>/dev/null; }

echo "== argument validation"
"$REVIEW" >/dev/null 2>&1; expect_rc 2 $? "no PR number -> usage"
"$REVIEW" 7 >/dev/null 2>&1; expect_rc 2 $? "no run id -> usage"
"$REVIEW" --run 'bad/id' 7 >/dev/null 2>&1; expect_rc 2 $? "bad run id rejected"
"$REVIEW" --run run1 --role security 7 >/dev/null 2>&1; expect_rc 2 $? "the old --role option is gone"
"$REVIEW" --run run1 --tier turbo 7 >/dev/null 2>&1; expect_rc 2 $? "bad tier rejected"
"$REVIEW" --run run1 --user-audit 7 >/dev/null 2>&1; expect_rc 2 $? "user audit needs --url"

echo "== deterministic-first: no Makefile -> refuse, no model call"
reset; pr_json claude/x "feat: x"
"$REVIEW" --run run1 7 >/dev/null 2>&1; expect_rc 1 $? "refuses without Makefile"
expect_not_contains "$(calls)" "agy " "no model called"
printf 'lint:\n\ttrue\ntest:\n\ttrue\ncheck:\n\ttrue\n' >Makefile

echo "== deterministic-first: make test fails -> abort, no model call, no gh"
reset
STUB_MAKE_RC=2 "$REVIEW" --run run1 7 >/dev/null 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "returns make's exit code"
expect_contains "$(cat "$T/err")" "ABORTED" "abort message"
expect_not_contains "$(calls)" "agy " "agy not called"
expect_not_contains "$(calls)" "claude " "claude not called"
expect_not_contains "$(calls)" "gh pr view" "PR not fetched"
STUB_MAKE_RC=2 "$REVIEW" --run run1 --user-audit --url http://127.0.0.1:8181/ 7 >/dev/null 2>&1
expect_rc 2 $? "user audit is deterministic-first too"

echo "== review: claude-authored PR -> agy, one combined checklist, review.md only"
reset; pr_json claude/fix-login "fix: login"
mkdir -p "$RD"; echo "PLAN-MARKER AC-001" >"$RD/plan.md"
out="$("$REVIEW" --run run1 7 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "review runs"
expect_contains "$(calls)" "make check" "make check ran first"
expect_not_contains "$(calls)" "make test" "make test is not the gate"
expect_contains "$out" "APPROVE by agy" "agy was the reviewer"
expect_contains "$(calls)" "gemini-4-neon-high" "high tier by default"
p="$(cat "$T/agy.prompt")"
for w in "Correctness against the plan" "Security" "Tests that would actually fail if the code were broken" "Maintainability" "at most one page" "PLAN-MARKER" "+print(1)" "Do NOT modify files"; do
  expect_contains "$p" "$w" "review prompt: $w"
done
[ -f "$RD/review.md" ] && ok "wrote .loop/runs/run1/review.md" || bad "review.md missing"
expect_not_contains "$(calls)" "pr comment" "no PR comment posted"

echo "== deterministic-first uses make check: lint fails, tests pass -> abort"
reset; pr_json claude/x "feat: x"
mv "$STUB/make" "$T/make.stub"
printf 'lint:\n\t@echo LINT-FAILED; false\ntest:\n\t@echo TESTS-PASSED\ncheck:\n\t$(MAKE) lint\n\t$(MAKE) test\n' >Makefile
"$REVIEW" --run run1 7 >/dev/null 2>"$T/err"; rc=$?
[ "$rc" -ne 0 ] && ok "review aborts when lint fails (rc=$rc)" || bad "review ran with failing lint"
expect_contains "$(cat "$T/err")" "LINT-FAILED" "shows the lint failure"
expect_not_contains "$(calls)" "agy " "no model called"
if "$REVIEW" --run run1 --user-audit --url http://127.0.0.1:8181/ 7 >/dev/null 2>&1; then bad "user audit ran with failing lint"; else ok "user audit aborts too"; fi
printf 'lint:\n\ttrue\ntest:\n\ttrue\n' >Makefile
"$REVIEW" --run run1 7 >/dev/null 2>"$T/err"; expect_rc 1 $? "Makefile without check: is refused"
expect_contains "$(cat "$T/err")" "check:" "says the check: target is missing"
mv "$T/make.stub" "$STUB/make"
printf 'lint:\n\ttrue\ntest:\n\ttrue\ncheck:\n\ttrue\n' >Makefile

echo "== review sets LOOP_AUTHOR_ENGINE so a quota fallback cannot self-review"
reset; pr_json claude/x "feat: x"
stub agy "echo 'Error: RESOURCE_EXHAUSTED: Quota exceeded for quota metric generate_requests_per_day' >&2; exit 1"
"$REVIEW" --run run1 7 >/dev/null 2>"$T/err"; rc=$?
expect_rc 75 "$rc" "claude-authored PR: agy over quota -> stop, not claude"
expect_not_contains "$(calls)" "claude -p" "claude never reviewed its own PR"
stub agy "echo \"agy \$*\" >>\"$T/calls\"; printf '%s' \"\$2\" >\"$T/agy.prompt\"
if [ -n \"\${STUB_OUT:-}\" ]; then cat \"\$STUB_OUT\"; else echo '# Review'; echo 'APPROVE by agy'; fi"

echo "== a review whose text talks about rate limits is just a review"
reset; pr_json claude/x "feat: x"
stub sleep "echo \"\$1\" >>\"$T/sleeps\""
printf '# Review\nREQUEST CHANGES\n| REV-001 | Major | api.py:9 | no retry on HTTP 429 / rate limit exceeded; quota exceeded is swallowed | add backoff |\n' >"$T/ratetext.md"
out="$(STUB_OUT="$T/ratetext.md" "$REVIEW" --run run1 7 2>"$T/err")"; rc=$?
expect_rc 0 "$rc" "review mentioning 429/rate limit/quota succeeds"
expect_contains "$(cat "$RD/review.md")" "no retry on HTTP 429" "review.md written as is"
expect_not_contains "$(calls)" "claude -p" "no fallback to claude"
[ ! -f "$T/sleeps" ] && ok "no retry" || bad "retried on review text"
rm -f "$STUB/sleep"

echo "== user audit: never against production ports"
for u in http://10.77.0.10:8081/ https://homeserver.tail74994d.ts.net:9081/ http://127.0.0.1:8083; do
  "$REVIEW" --run run1 --user-audit --url "$u" 7 >/dev/null 2>&1; expect_rc 2 $? "production URL refused: $u"
done

echo "== review: agy-authored PR -> claude"
reset; pr_json agy/new-ui "feat: ui"
out="$("$REVIEW" --run run1 --tier fast 7 2>/dev/null)"
expect_contains "$out" "APPROVE by claude" "claude was the reviewer"
expect_contains "$(calls)" "sonnet" "--tier fast honoured"

echo "== one page: long output is cut to PAGE_LINES"
reset; pr_json claude/x "feat: x"
seq 1 200 | sed 's/^/line /' >"$T/long.md"
STUB_OUT="$T/long.md" "$REVIEW" --run run1 7 >/dev/null 2>&1
[ "$(wc -l <"$RD/review.md")" -le 61 ] && ok "review.md is at most one page" || bad "review.md has $(wc -l <"$RD/review.md") lines"
expect_contains "$(cat "$RD/review.md")" "cut to one page" "says it was cut"

echo "== user audit: one persona, Playwright + axe-core, top 10, accepts the code as is"
reset; pr_json claude/x "feat: x"
LOOP_RUN_ID=run1 "$REVIEW" --user-audit --url http://127.0.0.1:8181/ 7 >/dev/null 2>&1; expect_rc 0 $? "user audit runs (run id from LOOP_RUN_ID)"
p="$(cat "$T/agy.prompt")"
for w in "ONE user audit" "http://127.0.0.1:8181/" "ONE realistic user persona" "Playwright" "axe-core" "docker run --rm --network host --entrypoint node mcr.microsoft.com/playwright/mcp" "never a production port" "at most the top 10 issues" "Accept the code as it is" "never code style" "PLAN-MARKER"; do
  expect_contains "$p" "$w" "user-audit prompt: $w"
done
[ -f "$RD/user-audit.md" ] && ok "wrote user-audit.md" || bad "user-audit.md missing"

echo "== triage: FIX / DEFER / DROP, BACKLOG.md, PR body"
reset; pr_json claude/x "feat: x" "My PR description"
echo "| REV-001 | Major | app.py:3 | wrong total |" >"$RD/review.md"
cat >"$T/triage.md" <<'MD'
```markdown
## FIX
- REV-001 — total ignores discounts (AC-002)
- USR-002 — Save button unreachable by keyboard (UX)
## DEFER
- USR-005 — add CSV export
## DROP
- REV-003 — rename helper (taste)
```
MD
out="$(STUB_OUT="$T/triage.md" "$REVIEW" --run run1 --triage 7 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "triage runs"
expect_not_contains "$(calls)" "make " "triage needs no make test"
expect_contains "$out" "FIX=2 DEFER=1 DROP=1" "prints the counts"
p="$(cat "$T/agy.prompt")"
for w in "FIX   - breaks an AC-NNN or REQ-NNN" "DEFER - real, but outside this plan's scope" "DROP  - not in the plan, cosmetic, or a matter of taste" "wrong total" "PLAN-MARKER" "## user-audit.md"; do
  expect_contains "$p" "$w" "triage prompt: $w"
done
[ -f "$RD/triage.md" ] && ok "wrote triage.md" || bad "triage.md missing"
expect_not_contains "$(cat "$RD/triage.md")" '```' "code fence stripped"
expect_contains "$(cat BACKLOG.md 2>/dev/null)" "- USR-005 — add CSV export (run run1, PR #7)" "DEFER line added to BACKLOG.md"
b="$(cat "$T/body.md" 2>/dev/null)"
expect_contains "$b" "My PR description" "PR body keeps the author's text"
expect_contains "$b" "- REV-001 — total ignores discounts (AC-002)" "PR body lists FIX items"
expect_contains "$b" "DEFER: 1 (added to BACKLOG.md) · DROP: 1" "PR body has the one-line DEFER/DROP count"
expect_not_contains "$b" "rename helper" "DROP items are not listed in the PR body"
find "$RD" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ' >"$T/files"
[ "$(cat "$T/files")" = "plan.md review.md triage.md user-audit.md " ] && ok "run folder holds only the 4 files" || bad "run folder: $(cat "$T/files")"

echo "== triage again: block replaced, BACKLOG.md not duplicated"
pr_json claude/x "feat: x" "$b"
printf '## FIX\n- none\n## DEFER\n- USR-005 — add CSV export\n## DROP\n- none\n' >"$T/triage2.md"
out="$(STUB_OUT="$T/triage2.md" "$REVIEW" --run run1 --triage 7 2>/dev/null)"
expect_contains "$out" "FIX=0 DEFER=1 DROP=0" "no FIX left"
[ "$(grep -c 'USR-005' BACKLOG.md)" -eq 1 ] && ok "BACKLOG.md line not duplicated" || bad "BACKLOG.md duplicated"
b="$(cat "$T/body.md")"
[ "$(grep -c 'loop:triage:start' <<<"$b")" -eq 1 ] && ok "one triage block in the PR body" || bad "triage block duplicated"
expect_contains "$b" "No FIX items." "updated block says no FIX items"
expect_not_contains "$b" "REV-001" "old FIX list replaced"

echo "== triage: human bug: comments are passed in as FIX"
reset; pr_json claude/x "feat: x"
STUB_OUT="$T/triage2.md" "$REVIEW" --run run1 --triage --bugs-from 99 7 >/dev/null 2>&1
expect_contains "$(cat "$T/agy.prompt")" "bug: totals are wrong" "bug: comment included"
expect_contains "$(cat "$T/agy.prompt")" "Every human bug report is FIX" "bug reports are FIX"

echo "== triage: malformed output writes nothing"
reset; pr_json claude/x "feat: x"
echo "looks fine to me" >"$T/bad.md"
cp "$RD/triage.md" "$T/before.md"
STUB_OUT="$T/bad.md" "$REVIEW" --run run1 --triage 7 >/dev/null 2>&1; expect_rc 1 $? "malformed triage fails"
cmp -s "$RD/triage.md" "$T/before.md" && ok "triage.md unchanged" || bad "triage.md overwritten"
[ ! -f "$T/body.md" ] && ok "PR body untouched" || bad "PR body edited"

finish
