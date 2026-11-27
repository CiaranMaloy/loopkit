#!/usr/bin/env bash
# Gate 1 check (Automated -> Staging). REPORT ONLY: never merges, never edits the repo.
# Run from the repo checkout. Every check runs even if an earlier one fails.
# Usage: loopkit/gate1-check.sh <PR-number>
# Exit:  0 if Gate 1 would pass, 1 otherwise, 2 on usage error.
set -uo pipefail
export PATH="$PATH:$HOME/.local/bin"
LOOPKIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PR="${1:-}"
if ! [[ "$PR" =~ ^[0-9]+$ ]]; then
  echo "Usage: $0 <PR-number>" >&2
  exit 2
fi

PASSES=0
FAILS=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass() { PASSES=$((PASSES + 1)); printf 'PASS  %s\n' "$1"; }
fail() { FAILS=$((FAILS + 1)); printf 'FAIL  %s%s\n' "$1" "${2:+ — $2}"; }
tailout() { tail -n "${2:-6}" "$1" | sed 's/^/      | /'; }

echo "== Gate 1 dry run for PR #$PR in $(basename "$PWD") (nothing is merged)"

META="$(gh pr view "$PR" --json baseRefName,headRefName,state 2>/dev/null || true)"
if [ -z "$META" ]; then
  fail "PR #$PR exists" "gh pr view failed"
else
  BASE="$(jq -r .baseRefName <<<"$META")"
  STATE="$(jq -r .state <<<"$META")"
  if [ "$BASE" = staging ]; then pass "PR targets staging"; else fail "PR targets staging" "base is '$BASE'"; fi
  if [ "$STATE" = OPEN ]; then pass "PR is open"; else fail "PR is open" "state is $STATE"; fi
fi

gh pr checks "$PR" >"$TMP/checks" 2>&1
case $? in
  0) pass "CI checks on the PR are green" ;;
  8) fail "CI checks on the PR are green" "checks still pending" ;;
  *) fail "CI checks on the PR are green"; tailout "$TMP/checks" ;;
esac

if ! command -v make >/dev/null 2>&1; then
  fail "make test passes" "make is not installed"
elif [ ! -f Makefile ]; then
  fail "make test passes" "no Makefile"
elif make test >"$TMP/make" 2>&1; then
  pass "make test passes"
else
  fail "make test passes"; tailout "$TMP/make" 8
fi

if "$LOOPKIT/noqa-count.sh" staging >"$TMP/noqa" 2>&1; then pass "noqa/type:ignore count not increased"; else fail "noqa/type:ignore count not increased"; tailout "$TMP/noqa" 3; fi
if "$LOOPKIT/golden.sh" golden >"$TMP/golden" 2>&1; then pass "golden/ cases pass"; else fail "golden/ cases pass"; tailout "$TMP/golden" 3; fi

for kind in usability-study plan-audit; do
  latest="$(find "$kind" -path "$kind/iter-*/summary.json" 2>/dev/null | sort -V | tail -n 1)"
  if [ -z "$latest" ]; then
    fail "$kind: latest summary has blocker + major == 0" "no $kind/iter-*/summary.json"
  elif jq -e '(.blocker + .major) == 0' "$latest" >/dev/null 2>&1; then
    pass "$kind: latest summary has blocker + major == 0 ($latest)"
  else
    fail "$kind: latest summary has blocker + major == 0" "$latest: blocker=$(jq .blocker "$latest") major=$(jq .major "$latest")"
  fi
done

NWO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true)"
# shellcheck disable=SC2016  # GraphQL variables, not shell
UNRESOLVED="$(gh api graphql -f query='
  query($owner:String!, $name:String!, $pr:Int!) {
    repository(owner:$owner, name:$name) {
      pullRequest(number:$pr) { reviewThreads(first:100) { nodes { isResolved } } }
    }
  }' -F owner="${NWO%%/*}" -F name="${NWO##*/}" -F pr="$PR" \
  --jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved == false)] | length' 2>/dev/null || echo "?")"
if [ "$UNRESOLVED" = 0 ]; then pass "zero unresolved review threads"; else fail "zero unresolved review threads" "unresolved=$UNRESOLVED"; fi

if [ -n "${GH_BOT_TOKEN:-${GITHUB_BOT_TOKEN:-}}" ]; then
  pass "bot token available for the merge (loopkit/bot-merge.sh)"
else
  fail "bot token available for the merge (loopkit/bot-merge.sh)" "GH_BOT_TOKEN not set"
fi

echo
if [ "$FAILS" -eq 0 ]; then
  echo "Gate 1 would PASS ($PASSES checks). Nothing merged. Next: loopkit/bot-merge.sh $PR"
else
  echo "Gate 1 would FAIL: $FAILS failed, $PASSES passed. Nothing merged."
fi
[ "$FAILS" -eq 0 ]
