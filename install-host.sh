#!/usr/bin/env bash
# Host setup for the improvement loop, run by the HUMAN (agents never run it; ~/.claude is
# protected). Idempotent. Today it sets one thing: "permissions.defaultMode": "auto" in
# ~/.claude/settings.json, merged with jq so every existing key is kept. Headless claude runs
# from loopkit/engine.sh also pass --permission-mode auto themselves; this makes interactive
# and other headless sessions on the host match. Deny rules and each repo's PreToolUse hook
# (protect-config.sh) still apply in auto mode.
# Usage: loopkit/install-host.sh [--apply]   (without --apply: print the diff, change nothing)
# Exit:  0 ok (or already set), 1 settings.json is not valid JSON, 2 usage.
set -euo pipefail

APPLY=0
case "${1:-}" in
  --apply) APPLY=1 ;;
  '') ;;
  *) echo "Usage: $0 [--apply]" >&2; exit 2 ;;
esac

S="$HOME/.claude/settings.json"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
if [ -f "$S" ]; then
  jq -e 'type == "object"' "$S" >/dev/null 2>&1 || { echo "install-host: $S is not valid JSON (an object); fix it by hand first. Nothing changed." >&2; exit 1; }
  cp "$S" "$TMP/old.json"
else
  echo '{}' >"$TMP/old.json"
fi
jq '.permissions = ((.permissions // {}) + {defaultMode: "auto"})' "$TMP/old.json" >"$TMP/new.json"

# Compare as formatted JSON so a diff means a real change, not whitespace.
jq . "$TMP/old.json" >"$TMP/old.fmt"
if cmp -s "$TMP/old.fmt" "$TMP/new.json"; then
  echo "install-host: $S already has permissions.defaultMode = \"auto\". Nothing to do."
  exit 0
fi
echo "install-host: changes to $S:"
diff -u --label "$S (now)" --label "$S (new)" "$TMP/old.fmt" "$TMP/new.json" || true

if [ "$APPLY" -eq 0 ]; then
  echo "install-host: dry run, nothing changed. Re-run with --apply to write it."
  exit 0
fi
mkdir -p "$(dirname "$S")"
if [ -f "$S" ]; then
  B="$S.bak.$(date +%Y%m%d-%H%M%S)"
  cp -p "$S" "$B"
  echo "install-host: backup: $B"
  cat "$TMP/new.json" >"$S"      # rewrite in place: keeps the file's owner and mode
else
  (umask 077 && cp "$TMP/new.json" "$S")
fi
echo "install-host: wrote $S"
