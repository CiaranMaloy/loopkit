#!/usr/bin/env bash
# PreToolUse safety hook blocking edits to CI workflows, lint/type configs, and hook configs,
# and blocking ANY access to secrets, SSH/gh credentials, *.env files, and production data.
# Supports BOTH:
#   - Antigravity camelCase PreToolUse JSON (toolCall.name / toolCall.args -> stdout JSON decision)
#   - Claude Code snake_case PreToolUse JSON (tool_name / tool_input -> stderr + exit 2)
set -euo pipefail

PAYLOAD="$(cat)"

if [ -z "$PAYLOAD" ]; then
  exit 0
fi

IS_AGY=0
if jq -e 'has("toolCall")' >/dev/null 2>&1 <<<"$PAYLOAD"; then
  IS_AGY=1
  TOOL_NAME="$(jq -r '.toolCall.name // ""' <<<"$PAYLOAD")"
  TARGET_PATH="$(jq -r '.toolCall.args.Path // .toolCall.args.TargetFile // .toolCall.args.path // .toolCall.args.file_path // ""' <<<"$PAYLOAD")"
  CMD_LINE="$(jq -r '.toolCall.args.CommandLine // .toolCall.args.command // ""' <<<"$PAYLOAD")"
  EDIT_TEXT="$(jq -r '[.toolCall.args.Target // "", .toolCall.args.Replacement // "", .toolCall.args.Content // ""] | join("\n")' <<<"$PAYLOAD")"
else
  TOOL_NAME="$(jq -r '.tool_name // ""' <<<"$PAYLOAD")"
  TARGET_PATH="$(jq -r '.tool_input.file_path // .tool_input.path // ""' <<<"$PAYLOAD")"
  CMD_LINE="$(jq -r '.tool_input.command // ""' <<<"$PAYLOAD")"
  EDIT_TEXT="$(jq -r '[.tool_input.old_string // "", .tool_input.new_string // "", .tool_input.content // ""] | join("\n")' <<<"$PAYLOAD")"
fi

deny() {
  local reason="$1"
  if [ "$IS_AGY" -eq 1 ]; then
    jq -n --arg reason "$reason" '{decision: "deny", reason: $reason}'
    exit 0
  else
    jq -n --arg reason "$reason" '{decision: "block", reason: $reason}'
    echo "BLOCKED by protect-config.sh: $reason" >&2
    exit 2
  fi
}

allow() {
  if [ "$IS_AGY" -eq 1 ]; then
    echo '{"decision": "allow"}'
  fi
  exit 0
}

# ---------------------------------------------------------------------------
# Sensitive paths: agents never read, list, or change
#   ~/homeserver/secrets/, ~/.ssh/, ~/.config/gh/, any *.env file,
#   or production data in /srv/prod/.
# Convention: production data lives in /srv/prod/<app>/, staging in
# /srv/apps/<app>-staging/. Anything else under /srv/apps/ is treated as
# misplaced production data and blocked too.
# Applies to EVERY tool (read, list, search, edit, write, shell).
# Shell commands that dump credentials or the environment (gh auth token,
# printenv, env) are also blocked. Shell checks are best-effort pattern matches.
# ---------------------------------------------------------------------------
AGENT_CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
[ -n "$AGENT_CWD" ] || AGENT_CWD="$PWD"

is_sensitive_path() {
  local p="$1"
  [ -n "$p" ] || return 1
  # Literal "~" / "$HOME" text in tool arguments is expanded here on purpose.
  # shellcheck disable=SC2088
  case "$p" in
    "~") p="$HOME" ;;
    "~/"*) p="$HOME/${p#"~/"}" ;;
  esac
  # shellcheck disable=SC2016
  p="${p//'${HOME}'/$HOME}"
  # shellcheck disable=SC2016
  p="${p//'$HOME'/$HOME}"
  [[ "$p" == /* ]] || p="$AGENT_CWD/$p"
  # Normalise ../ and follow symlinks (does not read file contents).
  p="$(realpath -m -- "$p" 2>/dev/null || printf '%s' "$p")"
  case "$p" in
    "$HOME/homeserver/secrets"|"$HOME/homeserver/secrets/"*) return 0 ;;
    */.ssh|*/.ssh/*) return 0 ;;
    "$HOME/.config/gh"|"$HOME/.config/gh/"*) return 0 ;;
    *.env) return 0 ;;
    /srv/prod|/srv/prod/*) return 0 ;;
    /srv|/srv/) return 0 ;;            # walking /srv would reach /srv/prod
    /srv/apps|/srv/apps/) return 0 ;;  # walking the parent could reach misplaced production data
    /srv/apps/*)
      local top="${p#/srv/apps/}"
      top="${top%%/*}"
      [[ "$top" == *-staging ]] || return 0
      ;;
  esac
  return 1
}

command_touches_sensitive() {
  local c="$1" m top
  grep -qE 'homeserver/secrets' <<<"$c" && return 0
  if grep -qE 'homeserver' <<<"$c" && grep -qE '(^|[^[:alnum:]_.-])secrets([/[:space:]"'\'';|&)]|$)' <<<"$c"; then
    return 0
  fi
  grep -qE '(^|[^[:alnum:]_])\.ssh([/[:space:]"'\'';|&)]|$)' <<<"$c" && return 0
  grep -qE '\.config/gh([/[:space:]"'\'';|&)]|$)' <<<"$c" && return 0
  grep -qE '\.env([[:space:]"'\'';|&)<>]|$)' <<<"$c" && return 0
  grep -qE '/srv/prod([/[:space:]"'\'';|&)<>*]|$)' <<<"$c" && return 0
  grep -qE '(^|[[:space:]"'\''=])/srv/?([[:space:]"'\'';|&)<>]|$)' <<<"$c" && return 0
  grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+auth[[:space:]]+token([^[:alnum:]_-]|$)' <<<"$c" && return 0
  # printenv / env used as a command (start of command, or after ; & | ( ` $( && ||)
  # shellcheck disable=SC2016
  grep -qE '(^|[;&|(`]|\$\()[[:space:]]*(sudo[[:space:]]+)?(/usr/bin/)?(printenv|env)([[:space:]]|$|[;&|)`])' <<<"$c" && return 0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    top="${m#/srv/apps}"
    top="${top#/}"
    [[ -n "$top" && "$top" == *-staging ]] || return 0
  done < <(grep -oE '/srv/apps(/[^/[:space:]"'\'';|&)<>]*)?' <<<"$c" || true)
  return 1
}

# Path-like arguments only (never file contents, so docs/compose files that
# merely mention these paths can still be edited).
if [ "$IS_AGY" -eq 1 ]; then
  PATH_ARGS="$(jq -r '
    ["CommandLine","command","Content","CodeContent","Replacement","ReplacementContent",
     "Target","TargetContent","ReplacementChunks","Instruction","Description"] as $skip
    | .toolCall.args // {}
    | [paths(type == "string") as $p | select(($p[0] | tostring) | IN($skip[]) | not) | getpath($p)]
    | .[]' <<<"$PAYLOAD")"
else
  case "$TOOL_NAME" in
    Grep) PATH_ARGS="$(jq -r '.tool_input | .path // empty, .glob // empty' <<<"$PAYLOAD")" ;;
    Glob) PATH_ARGS="$(jq -r '.tool_input | .path // empty, .pattern // empty' <<<"$PAYLOAD")" ;;
    *) PATH_ARGS="$(jq -r '.tool_input | .file_path // empty, .path // empty, .notebook_path // empty' <<<"$PAYLOAD")" ;;
  esac
fi

while IFS= read -r arg; do
  if is_sensitive_path "$arg"; then
    deny "Access to secrets, SSH/gh credentials, *.env files, or production data is forbidden: $arg"
  fi
done <<<"$PATH_ARGS"

if [ -n "$CMD_LINE" ] && command_touches_sensitive "$CMD_LINE"; then
  deny "Shell access to secrets, SSH/gh credentials, *.env files, or production data is forbidden."
fi

is_protected_path() {
  local p="$1"
  # Normalize leading ./
  p="${p#./}"
  case "$p" in
    .github/*|*/.github/*|.github) return 0 ;;
    .agents/hooks.json|*/.agents/hooks.json) return 0 ;;
    .claude/settings.json|*/.claude/settings.json|.claude/settings.local.json|*/.claude/settings.local.json) return 0 ;;
    ruff.toml|*/ruff.toml|.ruff.toml|*/.ruff.toml) return 0 ;;
    mypy.ini|*/mypy.ini|.mypy.ini|*/.mypy.ini) return 0 ;;
    .bandit|*/.bandit|.bandit.yaml|*/.bandit.yaml|.bandit.yml|*/.bandit.yml) return 0 ;;
    .gitleaks.toml|*/.gitleaks.toml) return 0 ;;
    .hadolint.yaml|*/.hadolint.yaml|.hadolint.yml|*/.hadolint.yml) return 0 ;;
    .pylintrc|*/.pylintrc|.jscpd.json|*/.jscpd.json|.semgrep.yml|*/.semgrep.yml|.semgrep.yaml|*/.semgrep.yaml) return 0 ;;
    loopkit/protect-config.sh|*/loopkit/protect-config.sh) return 0 ;;
  esac
  return 1
}

# 1. File-editing / writing tools
case "$TOOL_NAME" in
  edit_file|write_file|replace_file_content|multi_replace_file_content|Edit|Write|MultiEdit|NotebookEdit)
    if [ -n "$TARGET_PATH" ] && is_protected_path "$TARGET_PATH"; then
      deny "Editing protected CI, lint/type-check, or hook config is forbidden: $TARGET_PATH"
    fi
    # Guard pyproject.toml lint/type-check sections while allowing normal dependency edits
    if [[ "$TARGET_PATH" == "pyproject.toml" || "$TARGET_PATH" == */pyproject.toml ]]; then
      if printf '%s\n' "$EDIT_TEXT" | grep -qE '\[tool\.(ruff|mypy|bandit|pylint|pytest)'; then
        deny "Modifying linter/type-checker sections inside pyproject.toml is forbidden: $TARGET_PATH"
      fi
    fi
    ;;
esac

# 2. Shell execution tools
case "$TOOL_NAME" in
  run_command|Bash)
    if [ -n "$CMD_LINE" ]; then
      # Block direct pushes to main/master
      if printf '%s\n' "$CMD_LINE" | grep -qE 'git[[:space:]]+push([[:space:]]+[^;|&]*)[[:space:]]+(main|master)([[:space:]]|$|;)'; then
        deny "Direct git push to main/master is forbidden; open a PR instead."
      fi
      # Block gh branch-protection mutations
      if printf '%s\n' "$CMD_LINE" | grep -qiE 'gh[[:space:]]+api.*branches/.*/protection.*(-X|--method)[[:space:]]*(PUT|POST|PATCH|DELETE)'; then
        deny "Modifying GitHub branch protection via gh api is forbidden."
      fi
      # Block shell commands that mutate protected config files
      if printf '%s\n' "$CMD_LINE" | grep -qE '(\.github/|ruff\.toml|\.ruff\.toml|mypy\.ini|\.mypy\.ini|\.bandit|\.gitleaks\.toml|\.hadolint\.ya?ml|\.pylintrc|\.jscpd\.json|\.agents/hooks\.json|\.claude/settings(\.local)?\.json|protect-config\.sh)'; then
        if printf '%s\n' "$CMD_LINE" | grep -qE '(>|>>|\btee\b|\bsed[[:space:]]+-i\b|\brm\b|\bmv\b|\bcp\b|\bchmod\b|\btruncate\b|\bperl[[:space:]]+-pi\b|\bpython3?[[:space:]]+-c\b)'; then
          deny "Mutating protected CI, lint/type-check, or hook config via shell command is forbidden."
        fi
      fi
    fi
    ;;
esac

allow
