#!/usr/bin/env bash
# Send-only notification helper for loopkit.
# Reads credentials from ~/homeserver/secrets/loop-notify.env (mode 600); never echoes tokens.
# Usage: loopkit/notify.sh <message>
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <message>" >&2
  exit 2
fi

MESSAGE="$*"
ENV_FILE="${LOOP_NOTIFY_ENV:-$HOME/homeserver/secrets/loop-notify.env}"

if [ ! -f "$ENV_FILE" ]; then
  echo "Error: notification config not found at $ENV_FILE (create mode 600 with TELEGRAM_BOT_TOKEN+TELEGRAM_CHAT_ID, NTFY_URL, or NOTIFY_WEBHOOK_URL)" >&2
  exit 1
fi

PERMS="$(stat -c '%a' "$ENV_FILE" 2>/dev/null || echo "")"
if [ -n "$PERMS" ] && [ "$PERMS" != "600" ] && [ "$PERMS" != "400" ]; then
  echo "Warning: $ENV_FILE permissions are $PERMS (expected 600)." >&2
fi

set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

SENT=0

# 1. Telegram Bot API (sendMessage)
if [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_CHAT_ID:-}" ]; then
  PAYLOAD="$(jq -n --arg chat_id "$TELEGRAM_CHAT_ID" --arg text "$MESSAGE" '{chat_id: $chat_id, text: $text}')"
  curl -fsS --max-time 10 -o /dev/null \
    -X POST \
    -H "Content-Type: application/json" \
    -K <(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TELEGRAM_BOT_TOKEN") \
    -d "$PAYLOAD"
  SENT=1
fi

# 2. ntfy topic URL
if [ -n "${NTFY_URL:-}" ]; then
  if [ -n "${NTFY_TOKEN:-}" ]; then
    curl -fsS --max-time 10 -o /dev/null \
      -X POST \
      -K <(printf 'header = "Authorization: Bearer %s"\n' "$NTFY_TOKEN") \
      -d "$MESSAGE" \
      "$NTFY_URL"
  else
    curl -fsS --max-time 10 -o /dev/null \
      -X POST \
      -d "$MESSAGE" \
      "$NTFY_URL"
  fi
  SENT=1
fi

# 3. Generic JSON webhook (Slack/Discord/custom)
if [ -n "${NOTIFY_WEBHOOK_URL:-}" ]; then
  PAYLOAD="$(jq -n --arg msg "$MESSAGE" '{text: $msg, content: $msg}')"
  curl -fsS --max-time 10 -o /dev/null \
    -X POST \
    -H "Content-Type: application/json" \
    -K <(printf 'url = "%s"\n' "$NOTIFY_WEBHOOK_URL") \
    -d "$PAYLOAD"
  SENT=1
fi

if [ "$SENT" -eq 0 ]; then
  echo "Error: no supported notification target configured in $ENV_FILE" >&2
  exit 1
fi
