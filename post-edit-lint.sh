#!/usr/bin/env bash
# Level 1 (PostToolUse) lint hook: runs ruff format + ruff check --fix on edited Python files.
# Supports BOTH Antigravity PostToolUse (silent, prints `{}`) and Claude Code PostToolUse (<=20 lines).
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"
PAYLOAD="$(cat)"

IS_AGY=0
if jq -e 'has("toolCall")' >/dev/null 2>&1 <<<"$PAYLOAD"; then
  IS_AGY=1
  TOOL_NAME="$(jq -r '.toolCall.name // ""' <<<"$PAYLOAD")"
  TARGET_PATH="$(jq -r '.toolCall.args | .TargetFile // .Path // .AbsolutePath // .path // .file_path // ""' <<<"$PAYLOAD")"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
else
  TOOL_NAME="$(jq -r '.tool_name // ""' <<<"$PAYLOAD")"
  TARGET_PATH="$(jq -r '.tool_input.file_path // .tool_input.path // ""' <<<"$PAYLOAD")"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
fi

# Never reformat a file the agent only read. This lets agy use "matcher": "*" without
# knowing every write tool's name.
case "$TOOL_NAME" in
  Read|Glob|Grep|view_file|view_file_outline|view_code_item|list_dir|grep_search|find_by_name|codebase_search|run_command|Bash)
    TARGET_PATH="" ;;
esac

if [ -n "$CWD" ] && [ -d "$CWD" ]; then
  cd "$CWD"
fi

if [ -n "$TARGET_PATH" ] && [[ "$TARGET_PATH" == *.py ]] && [ -f "$TARGET_PATH" ] && command -v ruff >/dev/null 2>&1; then
  ruff format --quiet "$TARGET_PATH" >/dev/null 2>&1 || true
  if [ "$IS_AGY" -eq 1 ]; then
    ruff check --fix --quiet "$TARGET_PATH" >/dev/null 2>&1 || true
  else
    OUT="$(ruff check --fix "$TARGET_PATH" 2>&1 || true)"
    if [ -n "$OUT" ]; then
      printf '%s\n' "$OUT" | head -n 20 >&2
    fi
  fi
fi

if [ "$IS_AGY" -eq 1 ]; then
  echo '{}'
fi
