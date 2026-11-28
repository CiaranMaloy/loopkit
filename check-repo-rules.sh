#!/usr/bin/env bash
# Read-only check of a repo's GitHub setup for the improvement loop. Changes nothing.
# Usage: loopkit/check-repo-rules.sh <owner/repo>
# Env:   LOOP_HUMAN_LOGIN (default: repo owner) - the human who owns/approves.
#        GH_BOT_TOKEN / GITHUB_BOT_TOKEN (optional) - checked, never printed.
# Exit:  0 if no check fails (WARNs allowed), 1 if any check fails, 2 on usage error.
set -uo pipefail
export PATH="$PATH:$HOME/.local/bin"

REPO="${1:-}"
if ! [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "Usage: $0 <owner/repo>" >&2
  exit 2
fi
OWNER="${REPO%%/*}"
HUMAN="${LOOP_HUMAN_LOGIN:-$OWNER}"
LABELS=(needs-human human:decision human:secret human:account human:test human:merge approved)
CODEOWNER_PATHS=(/.github/ /.claude/ /.agents/ /pyproject.toml /Makefile)

PASSES=0
FAILS=0
WARNS=0
pass() { PASSES=$((PASSES + 1)); printf 'PASS  %s\n' "$1"; }
fail() { FAILS=$((FAILS + 1)); printf 'FAIL  %s%s\n' "$1" "${2:+ — $2}"; }
warn() { WARNS=$((WARNS + 1)); printf 'WARN  %s%s\n' "$1" "${2:+ — $2}"; }
check() { if [ "$2" = true ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# Read-only gh api wrapper: refuses anything that could write.
q() { jq -r "$2" <<<"$1" 2>/dev/null; } # q <json> <filter>

ghget() {
  local a
  for a in "$@"; do
    case "$a" in
      -X|--method|-f|-F|--field|--raw-field|--input) echo "ghget: refusing write flag $a" >&2; return 99 ;;
    esac
  done
  gh api "$@" 2>/dev/null
}

echo "== $REPO: branches"
for b in main staging; do
  if [ "$(ghget "repos/$REPO/branches/$b" --jq .name)" = "$b" ]; then pass "branch '$b' exists"; else fail "branch '$b' exists" "not found"; fi
done

echo "== repo merge settings"
RS="$(ghget "repos/$REPO" || echo '{}')"
check "'Automatically delete head branches' is off (staging is never deleted)" "$(q "$RS" '.delete_branch_on_merge == false')" "delete_branch_on_merge=$(q "$RS" .delete_branch_on_merge)"
check "merge commits allowed (staging -> main)" "$(q "$RS" '.allow_merge_commit == true')" "allow_merge_commit=$(q "$RS" .allow_merge_commit)"
check "squash merges allowed (feature -> staging)" "$(q "$RS" '.allow_squash_merge == true')" "allow_squash_merge=$(q "$RS" .allow_squash_merge)"

echo "== rulesets"
RULESETS="$(ghget "repos/$REPO/rulesets" || echo '[]')"
ruleset() { # ruleset <name> -> full JSON or empty
  local id
  id="$(jq -r --arg n "$1" '.[] | select(.name == $n) | .id' <<<"$RULESETS" | head -n 1)"
  [ -n "$id" ] && ghget "repos/$REPO/rulesets/$id"
}

M="$(ruleset protect-main || true)"
if [ -z "$M" ]; then
  fail "protect-main: ruleset exists" "no ruleset named protect-main"
else
  check "protect-main: ruleset active" "$(q "$M" '.enforcement == "active"')" "enforcement=$(q "$M" .enforcement)"
  check "protect-main: targets main" "$(q "$M" '[.conditions.ref_name.include[]?] | any(. == "~DEFAULT_BRANCH" or . == "refs/heads/main")')"
  check "protect-main: pull request required" "$(q "$M" 'any(.rules[]; .type == "pull_request")')"
  check "protect-main: 1 approval" "$(q "$M" '[.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count] | any(. == 1)')" \
    "required_approving_review_count=$(q "$M" '[.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count][0]')"
  check "protect-main: code-owner review required" "$(q "$M" '[.rules[] | select(.type == "pull_request") | .parameters.require_code_owner_review] | any(. == true)')" "require_code_owner_review is off"
  check "protect-main: conversation resolution required" "$(q "$M" '[.rules[] | select(.type == "pull_request") | .parameters.required_review_thread_resolution] | any(. == true)')" "required_review_thread_resolution is off"
  check "protect-main: 'check' status check required" "$(q "$M" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | any(. == "check")')"
  check "protect-main: force pushes blocked" "$(q "$M" 'any(.rules[]; .type == "non_fast_forward")')"
  check "protect-main: deletion blocked" "$(q "$M" 'any(.rules[]; .type == "deletion")')"
  check "protect-main: merge commits allowed" "$(q "$M" '[.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods // ["merge","squash","rebase"]] | any(index("merge"))')" "ruleset does not allow 'merge'"
  if [ "$(q "$M" '.bypass_actors == null')" = true ]; then
    fail "protect-main: admin bypass" "bypass list not visible to $(gh api user --jq .login 2>/dev/null); re-run as a repo admin (e.g. $HUMAN) to verify"
  else
    check "protect-main: admin bypass" "$(q "$M" 'any(.bypass_actors[]; (.actor_type == "RepositoryRole" and .actor_id == 5) or .actor_type == "OrganizationAdmin")')" "no admin role in bypass list"
  fi
fi

S="$(ruleset protect-staging || true)"
if [ -z "$S" ]; then
  fail "protect-staging: ruleset exists" "no ruleset named protect-staging"
else
  check "protect-staging: ruleset active" "$(q "$S" '.enforcement == "active"')" "enforcement=$(q "$S" .enforcement)"
  check "protect-staging: targets staging" "$(q "$S" '[.conditions.ref_name.include[]?] | any(. == "refs/heads/staging")')"
  check "protect-staging: pull request required" "$(q "$S" 'any(.rules[]; .type == "pull_request")')"
  check "protect-staging: 0 approvals" "$(q "$S" '[.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count] | any(. == 0)')"
  check "protect-staging: 'check' status check required" "$(q "$S" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | any(. == "check")')"
  check "protect-staging: branch must be up to date" "$(q "$S" '[.rules[] | select(.type == "required_status_checks") | .parameters.strict_required_status_checks_policy] | any(. == true)')"
  check "protect-staging: force pushes blocked" "$(q "$S" 'any(.rules[]; .type == "non_fast_forward")')"
  check "protect-staging: restrict deletions on" "$(q "$S" 'any(.rules[]; .type == "deletion")')"
  check "protect-staging: squash merges allowed" "$(q "$S" '[.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods // ["merge","squash","rebase"]] | any(index("squash"))')" "ruleset does not allow 'squash'"
  if [ "$(q "$S" '.bypass_actors == null')" = true ]; then
    fail "protect-staging: empty bypass list" "bypass list not visible to $(gh api user --jq .login 2>/dev/null); re-run as a repo admin to verify (current_user_can_bypass=$(q "$S" .current_user_can_bypass))"
  else
    check "protect-staging: empty bypass list" "$(q "$S" '(.bypass_actors | length) == 0')" "$(q "$S" '.bypass_actors | length') bypass actor(s)"
  fi
fi

echo "== CI"
check "a 'check' check has reported on main" "$(ghget "repos/$REPO/commits/main/check-runs" --jq '[.check_runs[].name] | any(. == "check")' || echo false)" \
  "required check 'check' has never run on main; PRs would block forever"

echo "== CODEOWNERS"
CO="$(ghget "repos/$REPO/contents/.github/CODEOWNERS?ref=main" --jq .content | base64 -d 2>/dev/null || true)"
if [ -z "$CO" ]; then
  fail "CODEOWNERS exists on main" ".github/CODEOWNERS not found"
else
  pass "CODEOWNERS exists on main"
  for p in "${CODEOWNER_PATHS[@]}"; do
    bare="${p#/}"; bare="${bare%/}"
    if grep -vE '^[[:space:]]*(#|$)' <<<"$CO" | awk -v b="$bare" '{ f=$1; sub(/^\//,"",f); sub(/\/$/,"",f); if (f==b && NF>=2) found=1 } END { exit !found }'; then
      pass "CODEOWNERS covers $p"
    else
      fail "CODEOWNERS covers $p" "no owner line for $p"
    fi
  done
  check "CODEOWNERS has no syntax errors" "$(ghget "repos/$REPO/codeowners/errors" --jq '(.errors | length) == 0' || echo false)"
fi

echo "== labels"
HAVE="$(ghget "repos/$REPO/labels" --paginate --jq '.[].name' || true)"
for l in "${LABELS[@]}"; do
  if grep -qxF -- "$l" <<<"$HAVE"; then pass "label '$l'"; else fail "label '$l'" "missing"; fi
done

echo "== bot identity for Gate 1 merges"
token_checks() { # token_checks <label> <token-or-empty-for-ambient>
  local label="$1" tok="$2" login hdr exp days role kind
  if [ -n "$tok" ]; then
    login="$(GH_TOKEN="$tok" gh api user --jq .login 2>/dev/null)"
    hdr="$(GH_TOKEN="$tok" gh api -i user 2>/dev/null | tr -d '\r')"
    case "$tok" in github_pat_*) kind=fine-grained ;; ghp_*) kind=classic ;; ghs_*) kind=app ;; *) kind=other ;; esac
  else
    login="$(gh api user --jq .login 2>/dev/null)"
    hdr="$(gh api -i user 2>/dev/null | tr -d '\r')"
    kind="$(gh auth status 2>&1 | sed -nE 's/.*Token: (github_pat_|ghp_|gho_|ghs_).*/\1/p' | head -n 1)"
    case "$kind" in github_pat_) kind=fine-grained ;; ghp_) kind=classic ;; gho_) kind=oauth ;; ghs_) kind=app ;; *) kind=unknown ;; esac
  fi
  if [ -z "$login" ]; then fail "$label: token works" "GitHub rejected it"; return; fi
  echo "INFO  $label authenticates as '$login' ($kind token)"
  check "$label: identity is not $HUMAN" "$([ "$login" != "$HUMAN" ] && echo true || echo false)" "it is $HUMAN's own account"
  role="$(ghget "repos/$REPO/collaborators/$login/permission" --jq .role_name || echo none)"
  check "$label: bot account '$login' has Write, not Admin" "$([ "$role" = write ] || [ "$role" = maintain ] && echo true || echo false)" "role=$role"
  exp="$(sed -nE 's/^[Gg]ithub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: (.*)$/\1/p' <<<"$hdr" | head -n 1)"
  # Not fine-grained is only a WARN when the damage is bounded: Write (not Admin) on the
  # repo AND the token expires. Admin rights or a never-expiring token make it a FAIL.
  if [ "$kind" = fine-grained ] || [ "$kind" = app ]; then
    pass "$label: fine-grained token"
  elif { [ "$role" = write ] || [ "$role" = maintain ]; } && [ -n "$exp" ]; then
    warn "$label: fine-grained token" "$kind token (acceptable for now: role=$role, expires $exp); prefer a fine-grained PAT or GitHub App limited to the app repos"
  else
    fail "$label: fine-grained token" "$kind token with role=$role$([ -z "$exp" ] && echo ' and no expiry'); must be fine-grained, or at least Write-only and expiring"
  fi
  if [ -z "$exp" ]; then
    fail "$label: expires within 90 days" "no expiry (token never expires)"
  else
    days=$(( ( $(date -d "$exp" +%s) - $(date +%s) ) / 86400 ))
    check "$label: expires within 90 days" "$([ "$days" -le 90 ] && echo true || echo false)" "expires $exp ($days days)"
    echo "INFO  $label expires $exp ($days days from now)"
  fi
}
token_checks "ambient gh login (what agents use)" ""
BOT_TOK="${GH_BOT_TOKEN:-${GITHUB_BOT_TOKEN:-}}"
if [ -n "$BOT_TOK" ]; then
  token_checks "GH_BOT_TOKEN" "$BOT_TOK"
else
  echo "INFO  GH_BOT_TOKEN not set: bot-merge.sh will merge as the ambient gh login (checked above)"
fi
unset BOT_TOK

echo
echo "check-repo-rules: $PASSES passed, $WARNS warnings, $FAILS failed ($REPO)"
[ "$FAILS" -eq 0 ]
