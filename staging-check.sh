#!/usr/bin/env bash
# Gate 1, after bot-merge.sh: wait for the staging deploy workflow, check the staging health
# URL, and notify the human with the staging link and a summary. Read-only (never deploys).
# Usage: loopkit/staging-check.sh --url <health-url> [--link <url>] [--summary <text>]
#                                 [--workflow <name>] [--wait <seconds>] [--no-notify]
#   --workflow  deploy workflow to wait for on the `staging` branch (default: deploy-staging)
#   --wait      max seconds to wait for the run and for health (default: 900)
# Env: CHECK_LIVE_NOTIFY (notify command, default loopkit/notify.sh), POLL_INTERVAL (default 15)
# Exit: 0 staging healthy, 1 deploy failed or health failed, 2 usage.
set -uo pipefail
export PATH="$PATH:$HOME/.local/bin"
LOOPKIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NOTIFY="${CHECK_LIVE_NOTIFY:-$LOOPKIT/notify.sh}"
POLL="${POLL_INTERVAL:-15}"
URL="" LINK="" SUMMARY="" WORKFLOW="deploy-staging" WAIT=900 DO_NOTIFY=1

usage() { echo "Usage: $0 --url <health-url> [--link <url>] [--summary <text>] [--workflow <name>] [--wait <s>] [--no-notify]" >&2; exit 2; }
while [ "$#" -gt 0 ]; do
  case "$1" in
    --url) URL="${2:-}"; shift 2 ;;
    --link) LINK="${2:-}"; shift 2 ;;
    --summary) SUMMARY="${2:-}"; shift 2 ;;
    --workflow) WORKFLOW="${2:-}"; shift 2 ;;
    --wait) WAIT="${2:-}"; shift 2 ;;
    --no-notify) DO_NOTIFY=0; shift ;;
    *) usage ;;
  esac
done
[[ "$URL" == https://* || "$URL" == http://* ]] || usage
[[ "$WAIT" =~ ^[0-9]+$ ]] || usage
[ -n "$LINK" ] || LINK="${URL%/health}/"

say() {
  echo "$1"
  if [ "$DO_NOTIFY" -eq 1 ]; then
    "$NOTIFY" "$1" || echo "staging-check: WARNING notify failed" >&2
  fi
}

# This host may not resolve its own MagicDNS name; fall back to the Tailscale IP.
resolve_args() {
  local hostport host port ip
  hostport="${URL#*://}"; hostport="${hostport%%/*}"
  host="${hostport%%:*}"
  port="${hostport##*:}"; [ "$port" = "$hostport" ] && port=443
  getent hosts "$host" >/dev/null 2>&1 && return 0
  command -v tailscale >/dev/null 2>&1 || return 0
  ip="$(tailscale ip -4 "${host%%.*}" 2>/dev/null | head -n 1)"
  [ -n "$ip" ] && printf -- '--resolve\n%s:%s:%s\n' "$host" "$port" "$ip"
}

DEADLINE=$(( $(date +%s) + WAIT ))

# 1. Wait for the latest deploy run on the staging branch to finish.
if [ -n "$WORKFLOW" ]; then
  while :; do
    run="$(gh run list --workflow "$WORKFLOW" --branch staging --limit 1 --json databaseId,status,conclusion,url 2>/dev/null | jq -c '.[0] // empty' 2>/dev/null)"
    status="$(jq -r '.status // ""' <<<"${run:-{\}}")"
    if [ -z "$run" ]; then
      echo "staging-check: no '$WORKFLOW' run found on staging yet"
    elif [ "$status" = completed ]; then
      conclusion="$(jq -r .conclusion <<<"$run")"
      if [ "$conclusion" != success ]; then
        say "[staging] deploy '$WORKFLOW' FAILED ($conclusion): $(jq -r .url <<<"$run"). ${SUMMARY}"
        exit 1
      fi
      echo "staging-check: '$WORKFLOW' succeeded ($(jq -r .url <<<"$run"))"
      break
    else
      echo "staging-check: '$WORKFLOW' is $status; waiting..."
    fi
    if [ "$(date +%s)" -ge "$DEADLINE" ]; then
      say "[staging] timed out after ${WAIT}s waiting for '$WORKFLOW' on staging. ${SUMMARY}"
      exit 1
    fi
    sleep "$POLL"
  done
fi

# 2. Health check with retries until the deadline.
mapfile -t extra < <(resolve_args)
while :; do
  code="$(curl -sS -o /dev/null --max-time 10 -w '%{http_code}' "${extra[@]}" "$URL" 2>/dev/null)"
  code="${code:-000}"
  if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
    say "[staging] live: $LINK (health $code). ${SUMMARY}"
    exit 0
  fi
  echo "staging-check: $URL -> $code"
  if [ "$(date +%s)" -ge "$DEADLINE" ]; then
    say "[staging] DOWN after deploy: $URL -> $code. ${SUMMARY}"
    exit 1
  fi
  sleep "$POLL"
done
