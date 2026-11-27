#!/usr/bin/env bash
# Polls open `needs-human` GitHub issues, extracts `done_check`, validates it against
# a strict read-only allowlist (rejecting destructive/shell-injection tokens), runs it
# with a 30s timeout (no shell eval), and closes + notifies when it passes.
# Usage:
#   loopkit/human-queue.sh [--wait] <owner/repo>
# Env: POLL_INTERVAL=60 (seconds), WAIT_TIMEOUT=0 (0 = wait indefinitely)
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"

WAIT_MODE=0
REPO=""

usage() {
  echo "Usage: $0 [--wait] <owner/repo>" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --wait)
      WAIT_MODE=1
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      if [ -z "$REPO" ]; then
        REPO="$1"
        shift
      else
        usage
      fi
      ;;
  esac
done

[ -z "$REPO" ] && usage

POLL_INTERVAL="${POLL_INTERVAL:-60}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-0}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NOTIFY_SH="$SCRIPT_DIR/notify.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

extract_done_check() {
  local body="$1"
  printf '%s\n' "$body" \
    | sed -nE 's/^[[:space:]]*done_check[[:space:]]*:[[:space:]]*(.+)$/\1/p' \
    | head -n 1 \
    | sed -E 's/^[[:space:]]+|[[:space:]]+$//g'
}

validate_done_check() {
  local cmd="$1"

  if [ -z "$cmd" ] || [[ "$cmd" == *$'\n'* ]]; then
    return 1
  fi

  # Reject checks that point at secrets, credentials, *.env files or production data
  # (done_check text comes from an issue body, so treat it as untrusted).
  if printf '%s\n' "$cmd" | grep -qE 'homeserver/secrets|(^|[^[:alnum:]_])\.ssh([/[:space:]]|$)|\.config/gh|\.env([[:space:]]|$)|/srv/prod|(^|[[:space:]])/srv/?([[:space:]]|$)'; then
    return 1
  fi

  # Reject shell metacharacters, redirections, pipes, chaining, subshells, substitutions
  # shellcheck disable=SC2016
  if [[ "$cmd" =~ [\;\|\&\<\>\`\(\)\{\}] ]] || [[ "$cmd" == *'$('* ]] || [[ "$cmd" == *'${'* ]]; then
    return 1
  fi

  # Reject dangerous/mutating commands or shell wrappers anywhere in the string
  if printf '%s\n' "$cmd" | grep -qiE '(^|[[:space:]])(rm|sudo|su|chmod|chown|mv|cp|dd|mkfs|kill|pkill|reboot|shutdown|eval|exec|source|bash|sh|zsh|dash|python|python3|perl|ruby|node|nc|netcat|ssh|scp|rsync|tee|sed|awk)([[:space:]]|$)'; then
    return 1
  fi

  # Reject write/upload flags on curl or gh. Only for those two commands, and
  # case-sensitive: -F/-O/-T are write flags there, but `test -f` / `test -d` are valid.
  if [[ "$cmd" == "curl "* || "$cmd" == "gh "* ]] \
    && printf '%s\n' "$cmd" | grep -qE '(^|[[:space:]])(-X|--request|-d|--data|--data-raw|--data-binary|--data-urlencode|-f|--field|--raw-field|-F|--form|--input|-T|--upload-file|-o|--output|-O|--remote-name|--method)([[:space:]]|=|$)'; then
    return 1
  fi

  # Strict read-only prefix allowlist
  if [[ "$cmd" == "curl -fsS "* ]]; then
    return 0
  elif [[ "$cmd" == "grep "* ]]; then
    return 0
  elif [[ "$cmd" == "test "* ]]; then
    return 0
  elif [[ "$cmd" == "gh "* ]]; then
    if printf '%s\n' "$cmd" | grep -qE '^gh[[:space:]]+(pr[[:space:]]+(view|list|checks|status|diff)|issue[[:space:]]+(view|list|status)|run[[:space:]]+(view|list)|repo[[:space:]]+view|release[[:space:]]+(view|list)|api[[:space:]]+[^[:space:]]+)([[:space:]]|$)'; then
      return 0
    fi
    return 1
  fi

  return 1
}

run_pass() {
  local issues_json="$TMP_DIR/issues.json"
  gh issue list --repo "$REPO" --label "needs-human" --state open \
    --json number,title,body,url --limit 50 >"$issues_json"

  local count
  count="$(jq 'length' "$issues_json")"
  if [ "$count" -eq 0 ]; then
    echo "No open needs-human issues in $REPO."
    return 0
  fi

  local remaining=0
  while IFS= read -r issue; do
    local num title url body done_check rc
    num="$(jq -r '.number' <<<"$issue")"
    title="$(jq -r '.title' <<<"$issue")"
    url="$(jq -r '.url' <<<"$issue")"
    body="$(jq -r '.body // ""' <<<"$issue")"

    done_check="$(extract_done_check "$body")"
    if [ -z "$done_check" ]; then
      echo "Issue #${num}: no done_check found; waiting on human."
      remaining=$((remaining + 1))
      continue
    fi

    if ! validate_done_check "$done_check"; then
      echo "Issue #${num}: REJECTED unsafe or non-allowlisted done_check." >&2
      remaining=$((remaining + 1))
      continue
    fi

    local -a cmd_args=()
    set -f
    read -r -a cmd_args <<<"$done_check"
    set +f

    echo "Issue #${num}: running validated done_check (30s timeout)..."
    set +e
    timeout 30s "${cmd_args[@]}" >/dev/null 2>&1
    rc=$?
    set -e

    if [ "$rc" -eq 0 ]; then
      echo "Issue #${num}: done_check PASSED — closing issue."
      gh issue comment --repo "$REPO" "$num" \
        --body "Automated \`done_check\` passed; closing this \`needs-human\` issue."
      gh issue close --repo "$REPO" "$num"
      if [ -x "$NOTIFY_SH" ]; then
        "$NOTIFY_SH" "[loopkit] ${REPO}#${num} resolved: ${title} (${URL:-$url})" || true
      fi
    else
      echo "Issue #${num}: still pending (exit $rc)."
      remaining=$((remaining + 1))
    fi
  done < <(jq -c '.[]' "$issues_json")

  return "$remaining"
}

START_TS="$(date +%s)"
while true; do
  # run_pass returns the number of still-open issues; capture it without tripping set -e
  # (run_pass toggles set -e internally, so `set +e` around the call is not enough).
  REMAINING=0
  run_pass || REMAINING=$?

  if [ "$WAIT_MODE" -eq 0 ] || [ "$REMAINING" -eq 0 ]; then
    exit 0
  fi

  if [ "$WAIT_TIMEOUT" -gt 0 ]; then
    ELAPSED=$(( $(date +%s) - START_TS ))
    if [ "$ELAPSED" -ge "$WAIT_TIMEOUT" ]; then
      echo "Timed out after ${ELAPSED}s with ${REMAINING} open needs-human issue(s)." >&2
      exit 1
    fi
  fi

  echo "Waiting ${POLL_INTERVAL}s for ${REMAINING} open needs-human issue(s)..." >&2
  sleep "$POLL_INTERVAL"
done
