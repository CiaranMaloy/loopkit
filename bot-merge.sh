#!/usr/bin/env bash
# Gate 1 merge with the bot identity. The ONLY loopkit script that uses the bot token.
# Squash-merges a PR into `staging`; refuses any other base branch (never main/master).
# Usage: loopkit/bot-merge.sh [--dry-run] <PR-number>
# Env:   GH_BOT_TOKEN (or GITHUB_BOT_TOKEN), exported by whoever launched the loop. Never printed.
#        LOOP_HUMAN_LOGIN (default: repo owner) - merge is refused if the token belongs to them.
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
if [ -z "$TOKEN" ]; then
  echo "bot-merge: GH_BOT_TOKEN is not set. Stop and open a needs-human + human:secret issue." >&2
  exit 3
fi

as_bot() { GH_TOKEN="$TOKEN" gh "$@"; }

BOT_LOGIN="$(as_bot api user --jq .login 2>/dev/null || true)"
if [ -z "$BOT_LOGIN" ]; then
  echo "bot-merge: GitHub rejected the bot token (expired or revoked?). Open a human:secret issue." >&2
  exit 3
fi
META="$(as_bot pr view "$PR" --json baseRefName,headRefName,state,url)"
BASE="$(jq -r .baseRefName <<<"$META")"
HEAD="$(jq -r .headRefName <<<"$META")"
STATE="$(jq -r .state <<<"$META")"
REPO_OWNER="$(as_bot repo view --json owner --jq .owner.login 2>/dev/null || true)"
HUMAN="${LOOP_HUMAN_LOGIN:-$REPO_OWNER}"

if [ "$BASE" != "staging" ]; then
  echo "bot-merge: REFUSED. PR #$PR targets '$BASE'; the bot only merges into staging (main is human-only)." >&2
  exit 4
fi
if [ "$STATE" != "OPEN" ]; then
  echo "bot-merge: REFUSED. PR #$PR is $STATE." >&2
  exit 4
fi
if [ -n "$HUMAN" ] && [ "$BOT_LOGIN" = "$HUMAN" ]; then
  echo "bot-merge: REFUSED. The bot token belongs to $HUMAN; use a separate bot account." >&2
  exit 4
fi

echo "bot-merge: PR #$PR ($HEAD -> $BASE) as $BOT_LOGIN"
if [ "$DRY_RUN" -eq 1 ]; then
  echo "bot-merge: dry run, not merging."
  exit 0
fi
as_bot pr merge "$PR" --squash --delete-branch
echo "bot-merge: merged PR #$PR into staging."
