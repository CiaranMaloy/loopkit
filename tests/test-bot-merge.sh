#!/usr/bin/env bash
# Tests for bot-merge.sh with a stub gh (no network). The token is fake and never printed.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

BM="$LOOPKIT_DIR/bot-merge.sh"
unset GH_BOT_TOKEN GITHUB_BOT_TOKEN
FAKE=github_pat_FAKE_for_tests

stub gh "echo \"gh \$* token=\$([ \"\${GH_TOKEN:-}\" = $FAKE ] && echo bot || echo other)\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'api user') echo \"\${STUB_LOGIN:-loop-bot}\" ;;
  'pr view') echo \"{\\\"baseRefName\\\":\\\"\${STUB_BASE:-staging}\\\",\\\"headRefName\\\":\\\"claude/x\\\",\\\"state\\\":\\\"\${STUB_STATE:-OPEN}\\\",\\\"url\\\":\\\"u\\\"}\" ;;
  'repo view') echo CiaranMaloy ;;
  'pr merge') exit 0 ;;
esac"
calls() { cat "$T/calls" 2>/dev/null; }

"$BM" >/dev/null 2>&1; expect_rc 2 $? "usage without PR number"
"$BM" 5 >/dev/null 2>"$T/err"; expect_rc 3 $? "refuses without GH_BOT_TOKEN"
expect_contains "$(cat "$T/err")" "human:secret" "tells agent to open a human:secret issue"

export GH_BOT_TOKEN="$FAKE"
rm -f "$T/calls"
out="$("$BM" 5 2>&1)"; rc=$?
expect_rc 0 "$rc" "merges a staging PR"
expect_contains "$(calls)" "gh pr merge 5 --squash --delete-branch token=bot" "merge runs with the bot token"
expect_not_contains "$out" "$FAKE" "token never printed"

rm -f "$T/calls"
STUB_BASE=main "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses PR into main"
expect_not_contains "$(calls)" "pr merge" "no merge attempted for main"
STUB_BASE=master "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses PR into master"
STUB_STATE=MERGED "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses closed/merged PR"
STUB_LOGIN=CiaranMaloy "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses when token is the human's own"

rm -f "$T/calls"
"$BM" --dry-run 5 >/dev/null 2>&1; expect_rc 0 $? "dry run ok"
expect_not_contains "$(calls)" "pr merge" "dry run never merges"

finish
