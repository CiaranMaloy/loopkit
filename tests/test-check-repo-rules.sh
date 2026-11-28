#!/usr/bin/env bash
# Tests for check-repo-rules.sh with a stub gh serving canned API responses (no network).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

CRR="$LOOPKIT_DIR/check-repo-rules.sh"
F="$T/fx"
mkdir -p "$F"
unset GH_BOT_TOKEN GITHUB_BOT_TOKEN

# Stub gh: logs argv; answers by endpoint from $F/<name>.json; honours --jq via real jq.
stub gh "printf '%s\n' \"\$*\" >>\"$T/calls\"
if [ \"\$1\" = auth ]; then echo \"  - Token: \${STUB_TOKEN_PREFIX:-github_pat_}xxxx\"; exit 0; fi
shift # 'api'
inc=0; [ \"\$1\" = -i ] && { inc=1; shift; }
ep=\"\$1\"; shift; jqf=''
while [ \$# -gt 0 ]; do case \"\$1\" in --jq) jqf=\"\$2\"; shift 2 ;; *) shift ;; esac; done
case \"\$ep\" in
  user) f=user ;;
  */branches/main) f=branch-main ;;
  */branches/staging) f=branch-staging ;;
  */rulesets) f=rulesets ;;
  repos/o/r) f=repo ;;
  */rulesets/1) f=rs-main ;;
  */rulesets/2) f=rs-staging ;;
  */commits/main/check-runs) f=checks ;;
  */contents/.github/CODEOWNERS*) f=codeowners ;;
  */codeowners/errors) f=co-errors ;;
  */labels) f=labels ;;
  */collaborators/*/permission) f=perm ;;
  *) exit 1 ;;
esac
[ -f \"$F/\$f.json\" ] || exit 1
[ \"\$inc\" = 1 ] && [ -z \"\${STUB_NO_EXPIRY:-}\" ] && printf 'Github-Authentication-Token-Expiration: %s\r\n\r\n' \"\$(date -u -d '+30 days' '+%Y-%m-%d %H:%M:%S UTC')\"
if [ -n \"\$jqf\" ]; then jq -r \"\$jqf\" \"$F/\$f.json\"; else cat \"$F/\$f.json\"; fi"

good_fixtures() {
  echo '{"login":"loop-bot"}' >"$F/user.json"
  echo '{"delete_branch_on_merge":false,"allow_merge_commit":true,"allow_squash_merge":true}' >"$F/repo.json"
  echo '{"name":"main"}' >"$F/branch-main.json"
  echo '{"name":"staging"}' >"$F/branch-staging.json"
  echo '[{"id":1,"name":"protect-main"},{"id":2,"name":"protect-staging"}]' >"$F/rulesets.json"
  cat >"$F/rs-main.json" <<'J'
{"name":"protect-main","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"]}},
 "bypass_actors":[{"actor_type":"RepositoryRole","actor_id":5,"bypass_mode":"always"}],
 "rules":[{"type":"deletion"},{"type":"non_fast_forward"},
  {"type":"pull_request","parameters":{"required_approving_review_count":1,"require_code_owner_review":true,"required_review_thread_resolution":true,"allowed_merge_methods":["merge","squash"]}},
  {"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"check"}]}}]}
J
  cat >"$F/rs-staging.json" <<'J'
{"name":"protect-staging","enforcement":"active","conditions":{"ref_name":{"include":["refs/heads/staging"]}},
 "bypass_actors":[],
 "rules":[{"type":"deletion"},{"type":"non_fast_forward"},
  {"type":"pull_request","parameters":{"required_approving_review_count":0,"allowed_merge_methods":["squash"]}},
  {"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"check"}]}}]}
J
  echo '{"check_runs":[{"name":"check"}]}' >"$F/checks.json"
  jq -n --arg c "$(printf '/.github/ @o\n/pyproject.toml @o\n/.agents/ @o\n/.claude/ @o\n/Makefile @o\n' | base64 -w0)" '{content:$c}' >"$F/codeowners.json"
  echo '{"errors":[]}' >"$F/co-errors.json"
  jq -n '[ "needs-human","human:decision","human:secret","human:account","human:test","human:merge","approved","bug" ] | map({name:.})' >"$F/labels.json"
  echo '{"role_name":"write"}' >"$F/perm.json"
}

echo "== fully configured repo passes"
good_fixtures
out="$(GH_BOT_TOKEN=github_pat_fake "$CRR" o/r)"; rc=$?
expect_rc 0 "$rc" "all checks pass"
[ "$rc" -eq 0 ] || grep -E '^(FAIL|INFO)' <<<"$out" | sed 's/^/      | /'
expect_not_contains "$out" "FAIL" "no FAIL lines"
expect_not_contains "$out" "github_pat_fake" "token never printed"

echo "== misconfigured repo fails with reasons"
rm -f "$F/branch-staging.json"
echo '{"delete_branch_on_merge":true,"allow_merge_commit":false,"allow_squash_merge":true}' >"$F/repo.json"
jq '.rules |= map(if .type == "pull_request" then .parameters.require_code_owner_review = false | .parameters.allowed_merge_methods = ["squash"] else . end) | .bypass_actors = []' "$F/rs-main.json" >"$F/x" && mv "$F/x" "$F/rs-main.json"
jq '.rules |= map(select(.type != "non_fast_forward" and .type != "deletion")) | .bypass_actors = [{"actor_type":"RepositoryRole","actor_id":5}]' "$F/rs-staging.json" >"$F/x" && mv "$F/x" "$F/rs-staging.json"
jq -n --arg c "$(printf '/.github/ @o\n' | base64 -w0)" '{content:$c}' >"$F/codeowners.json"
jq 'map(select(.name != "human:test"))' "$F/labels.json" >"$F/x" && mv "$F/x" "$F/labels.json"
echo '{"role_name":"admin"}' >"$F/perm.json"
out="$(STUB_TOKEN_PREFIX=ghp_ "$CRR" o/r)"; rc=$?
expect_rc 1 "$rc" "exit 1 when anything fails"
expect_contains "$out" "FAIL  branch 'staging' exists" "missing staging branch"
expect_contains "$out" "FAIL  protect-main: code-owner review required" "code-owner review off"
expect_contains "$out" "FAIL  protect-main: admin bypass" "no admin bypass"
expect_contains "$out" "FAIL  protect-staging: force pushes blocked" "force push allowed on staging"
expect_contains "$out" "FAIL  protect-staging: empty bypass list" "staging has bypass actors"
expect_contains "$out" "FAIL  CODEOWNERS covers /.claude/" "CODEOWNERS gap"
expect_contains "$out" "FAIL  label 'human:test'" "missing label"
expect_contains "$out" "has Write, not Admin — role=admin" "admin bot flagged"
expect_contains "$out" "FAIL  'Automatically delete head branches' is off" "auto-delete head branches flagged"
expect_contains "$out" "FAIL  merge commits allowed (staging -> main)" "repo merge commits off flagged"
expect_contains "$out" "FAIL  protect-main: merge commits allowed" "ruleset without merge method flagged"
expect_contains "$out" "FAIL  protect-staging: restrict deletions on" "staging deletable flagged"
expect_contains "$out" "FAIL  ambient gh login (what agents use): fine-grained token — classic token with role=admin" "classic token on an Admin bot is a FAIL"
expect_contains "$out" "INFO  GH_BOT_TOKEN not set: bot-merge.sh will merge as the ambient gh login" "missing bot token is INFO (ambient login is used)"
expect_not_contains "$out" "FAIL  GH_BOT_TOKEN" "missing bot token is not a FAIL"

echo "== the required check is named 'check' (make check), not the old 'test'"
good_fixtures
sed -i 's/{"context":"check"}/{"context":"test"}/' "$F/rs-main.json" "$F/rs-staging.json"
echo '{"check_runs":[{"name":"test"}]}' >"$F/checks.json"
out="$(GH_BOT_TOKEN=github_pat_fake "$CRR" o/r)"; rc=$?
expect_rc 1 "$rc" "old 'test' check name fails"
expect_contains "$out" "FAIL  protect-main: 'check' status check required" "protect-main still requires 'test'"
expect_contains "$out" "FAIL  protect-staging: 'check' status check required" "protect-staging still requires 'test'"
expect_contains "$out" "FAIL  a 'check' check has reported on main" "no 'check' run on main"

echo "== classic token: WARN only when Write (not Admin) and expiring"
good_fixtures
out="$(STUB_TOKEN_PREFIX=ghp_ GH_BOT_TOKEN=ghp_fakeclassic "$CRR" o/r)"; rc=$?
expect_rc 0 "$rc" "WARN does not fail the run"
expect_contains "$out" "WARN  ambient gh login (what agents use): fine-grained token — classic token (acceptable for now: role=write" "ambient classic + write + expiry -> WARN"
expect_contains "$out" "WARN  GH_BOT_TOKEN: fine-grained token" "bot classic + write + expiry -> WARN"
expect_contains "$out" "2 warnings" "both classic tokens counted as warnings"
expect_contains "$out" "0 failed" "no failures"
expect_not_contains "$out" "ghp_fakeclassic" "token never printed"
out="$(STUB_NO_EXPIRY=1 STUB_TOKEN_PREFIX=ghp_ GH_BOT_TOKEN=ghp_fakeclassic "$CRR" o/r)"; rc=$?
expect_rc 1 "$rc" "never-expiring classic token fails the run"
expect_contains "$out" "FAIL  GH_BOT_TOKEN: fine-grained token — classic token with role=write and no expiry" "classic + no expiry -> FAIL"
expect_contains "$out" "FAIL  GH_BOT_TOKEN: expires within 90 days — no expiry" "no-expiry also flagged on its own"
out="$(STUB_NO_EXPIRY=1 GH_BOT_TOKEN=github_pat_fake "$CRR" o/r)"; rc=$?
expect_contains "$out" "PASS  GH_BOT_TOKEN: fine-grained token" "fine-grained stays PASS"
expect_rc 1 "$rc" "fine-grained but never-expiring token still fails the run"
expect_contains "$out" "FAIL  GH_BOT_TOKEN: expires within 90 days" "and the expiry is what fails"

echo "== bypass list hidden from non-admin token"
good_fixtures
jq '.bypass_actors = null' "$F/rs-main.json" >"$F/x" && mv "$F/x" "$F/rs-main.json"
out="$(GH_BOT_TOKEN=github_pat_fake "$CRR" o/r)"; rc=$?
expect_contains "$out" "bypass list not visible" "says it cannot verify instead of guessing"
expect_rc 1 "$rc" "an unverifiable bypass list fails the run (never a silent PASS)"
grep -qE '^FAIL .*bypass list not visible' <<<"$out" && ok "the hidden bypass list is reported as FAIL" || bad "hidden bypass list not reported as FAIL"

echo "== read-only"
expect_not_contains "$(cat "$T/calls")" " -X " "never sends -X"
expect_not_contains "$(grep -vE '^api graphql' "$T/calls")" " -f " "never sends -f fields"
"$CRR" >/dev/null 2>&1; expect_rc 2 $? "usage error without owner/repo"

finish
