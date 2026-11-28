#!/usr/bin/env bash
# Gate 1 merge with the bot identity. The ONLY loopkit script that uses the bot token.
# Squash-merges a PR into `staging`; refuses any other base branch (never main/master).
# Identity: GH_BOT_TOKEN (or GITHUB_BOT_TOKEN) when exported by whoever launched the loop,
# otherwise the ambient `gh` login. Either way, before merging it checks that the identity is
# not the human (LOOP_HUMAN_LOGIN, default: the repo owner) and has Write (or Maintain) on the
# repo, not Admin. The token is never printed. Token type and expiry are checked by
# check-repo-rules.sh (fine-grained preferred; classic accepted if Write-only and expiring
# within 90 days).
# Usage: loopkit/bot-merge.sh [--dry-run] <PR-number>
# Exit:  0 merged (or dry run ok), 2 usage, 3 no usable identity (human:secret), 4 refused.
set -euo pipefail
export PATH="$PATH:$HOME/.local/bin"

DRY_RUN=0
PR=""
for a in "$@"; do
  case "$a" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) PR="" ; break ;;
    *) PR="$a" ;;
  esac
done
if ! [[ "$PR" =~ ^[0-9]+$ ]]; then
  echo "Usage: $0 [--dry-run] <PR-number>" >&2
  exit 2
fi

TOKEN="${GH_BOT_TOKEN:-${GITHUB_BOT_TOKEN:-}}"
if [ -n "$TOKEN" ]; then
  IDENTITY="GH_BOT_TOKEN"
  as_bot() { GH_TOKEN="$TOKEN" gh "$@"; }
else
  IDENTITY="ambient gh login"
  as_bot() { gh "$@"; }
fi

BOT_LOGIN="$(as_bot api user --jq .login 2>/dev/null || true)"
if [ -z "$BOT_LOGIN" ]; then
  echo "bot-merge: no usable GitHub identity ($IDENTITY rejected, expired or not logged in). Stop and open a needs-human + human:secret issue." >&2
  exit 3
fi
NWO="$(as_bot repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)"
HUMAN="${LOOP_HUMAN_LOGIN:-${NWO%%/*}}"
refuse() { echo "bot-merge: REFUSED. $1" >&2; exit 4; }

[ -n "$NWO" ] || refuse "Could not read the repository (gh repo view failed)."
[ -n "$HUMAN" ] || refuse "Could not determine the human's login; set LOOP_HUMAN_LOGIN."
if [ "${BOT_LOGIN,,}" = "${HUMAN,,}" ]; then
  refuse "The $IDENTITY belongs to $HUMAN (the human); merges must use a separate bot account."
fi
ROLE="$(as_bot api "repos/$NWO/collaborators/$BOT_LOGIN/permission" --jq .role_name 2>/dev/null || echo none)"
case "$ROLE" in
  write|maintain) ;;
  admin) refuse "$BOT_LOGIN ($IDENTITY) has Admin on $NWO; the bot must have Write, not Admin." ;;
  *) refuse "$BOT_LOGIN ($IDENTITY) has role '$ROLE' on $NWO; the bot needs Write." ;;
esac

META="$(as_bot pr view "$PR" --json baseRefName,headRefName,state,url)"
BASE="$(jq -r .baseRefName <<<"$META")"
HEAD="$(jq -r .headRefName <<<"$META")"
STATE="$(jq -r .state <<<"$META")"
[ "$BASE" = "staging" ] || refuse "PR #$PR targets '$BASE'; the bot only merges into staging (main is human-only)."
[ "$STATE" = "OPEN" ] || refuse "PR #$PR is $STATE."

echo "bot-merge: PR #$PR ($HEAD -> $BASE) as $BOT_LOGIN ($IDENTITY, role $ROLE)"
if [ "$DRY_RUN" -eq 1 ]; then
  echo "bot-merge: dry run, not merging."
  exit 0
fi
as_bot pr merge "$PR" --squash --delete-branch
echo "bot-merge: merged PR #$PR into staging."
