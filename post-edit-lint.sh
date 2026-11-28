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
  TARGET_PATH="$(jq -r '.toolCall.args | .TargetFile // .target_file // .FilePath // .file_path // .Path // .AbsolutePath // .path // ""' <<<"$PAYLOAD")"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
else
  TOOL_NAME="$(jq -r '.tool_name // ""' <<<"$PAYLOAD")"
  TARGET_PATH="$(jq -r '.tool_input.file_path // .tool_input.path // ""' <<<"$PAYLOAD")"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
fi

# Lint only after an edit, never after a read (so agy can use "matcher": "*").
#   - known edit/write tools (Claude Code and agy) -> lint
#   - known read-only, search and shell tools      -> skip
#   - unknown tools: lint only if the arguments carry new file content
EDIT_KEYS='["CodeContent","ReplacementContent","ReplacementChunks","Content","content","new_string","edits","new_source","Patch","patch"]'
case "$TOOL_NAME" in
  Edit|Write|MultiEdit|NotebookEdit) ;;
  write_file|write_to_file|edit_file|create_file|update_file|replace|replace_file_content|multi_replace_file_content|apply_edits) ;;
  Read|Glob|Grep|LS|Bash|read_file|read_many_files|view_file|view_file_outline|view_code_item|list_dir|list_directory|glob|grep_search|search_file_content|find_by_name|codebase_search|run_command|run_shell_command|read_terminal|command_status|read_url_content|search_web|web_fetch)
    TARGET_PATH="" ;;
  *)
    if ! jq -e --argjson k "$EDIT_KEYS" '(.toolCall.args // .tool_input // {}) | keys | any(IN($k[]))' >/dev/null 2>&1 <<<"$PAYLOAD"; then
      TARGET_PATH=""
    fi ;;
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
