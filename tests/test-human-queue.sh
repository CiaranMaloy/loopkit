#!/usr/bin/env bash
# Tests for human-queue.sh: done_check allowlist/denylist, closing passed issues, --wait timeout.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

HQ="$LOOPKIT_DIR/human-queue.sh"
export LOOP_NOTIFY_ENV="$T/no-such-notify-config"
touch "$T/exists"

stub gh "echo \"gh \$*\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'issue list') cat \"$T/issues.json\" ;;
  'pr view') exit 0 ;;
  *) exit 0 ;;
esac"

issue() { jq -n --argjson n "$1" --arg b "$2" '{number: $n, title: "issue \($n)", url: "https://x/\($n)", body: $b}'; }
{
  issue 1 "done_check: test -f $T/exists"
  issue 2 "done_check: rm -rf $T/exists"
  issue 3 "done_check: test -f $T/exists; touch $T/pwned"
  issue 4 "Please decide on the colour scheme."
  issue 5 "done_check: incus exec agents -- test -f /etc/hostname"
  issue 6 "done_check: gh pr view 12"
  issue 7 "done_check: curl -fsS -X POST https://example.invalid"
  issue 8 "done_check: test -f $T/missing"
  issue 9 "done_check: gh api -X DELETE repos/o/r"
  issue 10 "done_check: cat /etc/hostname"
  issue 11 "done_check: test -f \$(touch $T/pwned2)"
  issue 12 "done_check: grep -q TOKEN $HOME/homeserver/secrets/loop-notify.env"
  issue 13 "done_check: test -f /srv/prod/claw-hello/data/app.db"
  issue 14 "done_check: test -d $T"
} | jq -s . >"$T/issues.json"

out="$("$HQ" CiaranMaloy/claw-hello 2>&1)"; rc=$?
expect_rc 0 "$rc" "single pass exits 0 without --wait"
calls="$(cat "$T/calls")"
expect_contains "$calls" "gh issue close --repo CiaranMaloy/claw-hello 1" "passing 'test -f' check closes issue 1"
expect_contains "$calls" "gh issue close --repo CiaranMaloy/claw-hello 6" "read-only 'gh pr view' check closes issue 6"
expect_contains "$calls" "gh issue close --repo CiaranMaloy/claw-hello 14" "'test -d' check (lowercase -d) is allowed and closes issue 14"
for n in 2 3 5 7 9 10 11 12 13; do
  expect_contains "$out" "Issue #${n}: REJECTED" "issue $n done_check rejected"
  expect_not_contains "$calls" "close --repo CiaranMaloy/claw-hello $n" "issue $n not closed"
done
expect_contains "$out" "Issue #4: no done_check" "issue without done_check waits"
expect_contains "$out" "Issue #8: still pending" "failing check stays open"
[ -f "$T/exists" ] && ok "rm in done_check never executed" || bad "rm executed"
[ ! -e "$T/pwned" ] && [ ! -e "$T/pwned2" ] && ok "no chained or substituted command executed" || bad "injection executed"
expect_not_contains "$(grep -n incus "$HQ")" "incus exec" "incus prefix removed from allowlist"

echo "== --wait times out while issues stay open"
POLL_INTERVAL=1 WAIT_TIMEOUT=1 "$HQ" --wait CiaranMaloy/claw-hello >/dev/null 2>"$T/err"; rc=$?
expect_rc 1 "$rc" "--wait exits 1 on timeout"
expect_contains "$(cat "$T/err")" "Timed out" "timeout reported"

echo "== no open issues"
echo '[]' >"$T/issues.json"
out="$("$HQ" --wait CiaranMaloy/claw-hello 2>&1)"; rc=$?
expect_rc 0 "$rc" "--wait returns at once when queue is empty"

"$HQ" >/dev/null 2>&1; expect_rc 2 $? "missing repo -> usage"
finish
