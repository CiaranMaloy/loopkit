#!/usr/bin/env bash
# Tests for bot-merge.sh with a stub gh (no network). The token is fake and never printed.
# Two identities: GH_BOT_TOKEN when exported, else the ambient gh login. Either one must not
# be the human and must have Write (or Maintain), not Admin.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

BM="$LOOPKIT_DIR/bot-merge.sh"
unset GH_BOT_TOKEN GITHUB_BOT_TOKEN LOOP_HUMAN_LOGIN
FAKE=github_pat_FAKE_for_tests

stub gh "echo \"gh \$* token=\$([ \"\${GH_TOKEN:-}\" = $FAKE ] && echo bot || echo ambient)\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'api user') [ -n \"\${STUB_NOLOGIN:-}\" ] && exit 1; echo \"\${STUB_LOGIN:-loop-bot}\" ;;
  'api repos/'*) echo \"\${STUB_ROLE:-write}\" ;;
  'pr view') echo \"{\\\"baseRefName\\\":\\\"\${STUB_BASE:-staging}\\\",\\\"headRefName\\\":\\\"claude/x\\\",\\\"state\\\":\\\"\${STUB_STATE:-OPEN}\\\",\\\"url\\\":\\\"u\\\"}\" ;;
  'repo view') echo \"\${STUB_NWO-CiaranMaloy/claw-hello}\" ;;
  'pr merge') exit 0 ;;
esac"
calls() { cat "$T/calls" 2>/dev/null; }

"$BM" >/dev/null 2>&1; expect_rc 2 $? "usage without PR number"

echo "== GH_BOT_TOKEN path"
export GH_BOT_TOKEN="$FAKE"
rm -f "$T/calls"
out="$("$BM" 5 2>&1)"; rc=$?
expect_rc 0 "$rc" "merges a staging PR"
expect_contains "$(calls)" "gh pr merge 5 --squash --delete-branch token=bot" "merge runs with the bot token"
expect_contains "$(calls)" "collaborators/loop-bot/permission" "checks the bot's repo role"
expect_contains "$out" "as loop-bot (GH_BOT_TOKEN, role write)" "says which identity merged"
expect_not_contains "$out" "$FAKE" "token never printed"

rm -f "$T/calls"
STUB_BASE=main "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses PR into main"
expect_not_contains "$(calls)" "pr merge" "no merge attempted for main"
STUB_BASE=master "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses PR into master"
STUB_STATE=MERGED "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses closed/merged PR"
STUB_LOGIN=CiaranMaloy "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses when token is the human's own"
STUB_LOGIN=ciaranmaloy "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "human check ignores case (GitHub logins are case-insensitive)"
rm -f "$T/calls"
STUB_ROLE="admin" "$BM" 5 >/dev/null 2>"$T/err"; expect_rc 4 $? "refuses a token whose account has Admin"
expect_contains "$(cat "$T/err")" "Admin" "says why (Admin)"
expect_not_contains "$(calls)" "pr merge" "no merge with an Admin identity"
STUB_ROLE="read" "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "refuses read-only identity"
STUB_ROLE=maintain "$BM" 5 >/dev/null 2>&1; expect_rc 0 $? "maintain is accepted (Write-level, not Admin)"
STUB_NOLOGIN=1 "$BM" 5 >/dev/null 2>"$T/err"; expect_rc 3 $? "rejected token -> exit 3"
expect_contains "$(cat "$T/err")" "human:secret" "tells agent to open a human:secret issue"
LOOP_HUMAN_LOGIN=someone-else STUB_LOGIN=CiaranMaloy "$BM" 5 >/dev/null 2>&1; expect_rc 0 $? "LOOP_HUMAN_LOGIN overrides the repo owner"
rm -f "$T/calls"
"$BM" --dry-run 5 >/dev/null 2>&1; expect_rc 0 $? "dry run ok"
expect_not_contains "$(calls)" "pr merge" "dry run never merges"

echo "== no GH_BOT_TOKEN: ambient gh login, after the same checks"
unset GH_BOT_TOKEN
rm -f "$T/calls"
out="$("$BM" 5 2>&1)"; rc=$?
expect_rc 0 "$rc" "merges with the ambient gh login"
expect_contains "$(calls)" "gh pr merge 5 --squash --delete-branch token=ambient" "merge runs as the ambient login"
expect_contains "$out" "as loop-bot (ambient gh login, role write)" "says it used the ambient login"
rm -f "$T/calls"
STUB_LOGIN=CiaranMaloy "$BM" 5 >/dev/null 2>"$T/err"; expect_rc 4 $? "ambient login that is the human is refused"
expect_contains "$(cat "$T/err")" "belongs to CiaranMaloy" "says it is the human's account"
expect_not_contains "$(calls)" "pr merge" "no merge as the human"
STUB_ROLE="admin" "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "ambient login with Admin is refused"
STUB_ROLE=none "$BM" 5 >/dev/null 2>&1; expect_rc 4 $? "ambient login without access is refused"
STUB_NOLOGIN=1 "$BM" 5 >/dev/null 2>"$T/err"; expect_rc 3 $? "no usable identity -> exit 3"
expect_contains "$(cat "$T/err")" "human:secret" "no identity -> human:secret issue"
STUB_NWO="" "$BM" 5 >/dev/null 2>"$T/err"; expect_rc 4 $? "refuses when the human cannot be determined"
grep -qE 'GH_BOT_TOKEN|GITHUB_BOT_TOKEN|GH_TOKEN' "$T/calls" && bad "token variable leaked into gh args" || ok "no token variable in any gh call"

finish
