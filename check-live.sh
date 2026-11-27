#!/usr/bin/env bash
# Checks that every production URL in the live-URL config answers (HTTP 2xx/3xx).
# Run at the start and end of every loop phase and every setup task. Read-only.
# On any failure it alerts the human via notify.sh and exits 1.
# Usage: loopkit/check-live.sh [--phase <label>] [--no-notify]
# Env:   LIVE_URLS_FILE (default: $HOME/work/loopkit/live-urls.conf)
#        LIVE_TIMEOUT (seconds per URL, default 10)
#        CHECK_LIVE_NOTIFY (notify command, default: loopkit/notify.sh)
set -uo pipefail
export PATH="$PATH:$HOME/.local/bin"
LOOPKIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="${LIVE_URLS_FILE:-$HOME/work/loopkit/live-urls.conf}"
TIMEOUT="${LIVE_TIMEOUT:-10}"
NOTIFY="${CHECK_LIVE_NOTIFY:-$LOOPKIT/notify.sh}"
PHASE=""
DO_NOTIFY=1

while [ "$#" -gt 0 ]; do
  case "$1" in
    --phase) PHASE="${2:-}"; shift 2 ;;
    --no-notify) DO_NOTIFY=0; shift ;;
    -h|--help) echo "Usage: $0 [--phase <label>] [--no-notify]" >&2; exit 2 ;;
    *) echo "Usage: $0 [--phase <label>] [--no-notify]" >&2; exit 2 ;;
  esac
done

if [ ! -r "$CONF" ]; then
  echo "check-live: config not found: $CONF" >&2
  exit 2
fi

# This host may not resolve its own MagicDNS name; fall back to the Tailscale IP.
resolve_args() {
  local url="$1" hostport host port ip
  hostport="${url#*://}"; hostport="${hostport%%/*}"
  host="${hostport%%:*}"
  port="${hostport##*:}"; [ "$port" = "$hostport" ] && port=443
  getent hosts "$host" >/dev/null 2>&1 && return 0
  command -v tailscale >/dev/null 2>&1 || return 0
  ip="$(tailscale ip -4 "${host%%.*}" 2>/dev/null | head -n 1)"
  [ -n "$ip" ] && printf -- '--resolve\n%s:%s:%s\n' "$host" "$port" "$ip"
}

DOWN=()
N=0
while read -r url name _; do
  case "$url" in ''|'#'*) continue ;; esac
  N=$((N + 1))
  name="${name:-$url}"
  mapfile -t extra < <(resolve_args "$url")
  code="$(curl -sS -o /dev/null --max-time "$TIMEOUT" -w '%{http_code}' "${extra[@]}" "$url" 2>/dev/null)"
  code="${code:-000}"
  if [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
    printf 'UP    %-14s %s (%s)\n' "$name" "$url" "$code"
  else
    printf 'DOWN  %-14s %s (%s)\n' "$name" "$url" "$code"
    DOWN+=("$name $url ($code)")
  fi
done <"$CONF"

if [ "$N" -eq 0 ]; then
  echo "check-live: no URLs configured in $CONF" >&2
  exit 2
fi

if [ "${#DOWN[@]}" -eq 0 ]; then
  echo "check-live: all $N production URL(s) up${PHASE:+ [$PHASE]}"
  exit 0
fi

MSG="[check-live]${PHASE:+ [$PHASE]} PRODUCTION DOWN: ${DOWN[*]}"
echo "$MSG" >&2
if [ "$DO_NOTIFY" -eq 1 ]; then
  "$NOTIFY" "$MSG" || echo "check-live: WARNING notify failed; alert the human another way" >&2
fi
exit 1
