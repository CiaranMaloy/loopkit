#!/usr/bin/env bash
# PreToolUse safety hook for the improvement loop. Supports BOTH:
#   - Antigravity camelCase PreToolUse JSON (toolCall.name / toolCall.args -> stdout JSON decision)
#   - Claude Code snake_case PreToolUse JSON (tool_name / tool_input -> stderr + exit 2)
#
# Blocks:
#   1. ANY access (read/list/search/edit/write/shell) to ~/homeserver/secrets/, ~/.ssh/,
#      ~/.config/gh/, *.env / .env.* files (.env.example/.sample/.template allowed), .envrc,
#      ~/.git-credentials, ~/.netrc, agent login tokens, production data in /srv/prod/ (and
#      /srv itself), and any /srv/apps/<name> folder whose name does not end in -staging.
#   2. Editing (any tool that is not read-only, or a mutating shell command) of .github/,
#      lint/type/security configs, .pre-commit-config.yaml, .git/hooks/ and .git/config, the
#      [tool.*] lint sections of pyproject.toml, hook configs, the loopkit toolkit
#      ($HOME/work/loopkit/) and the improvement-loop skill.
#   3. Shell commands that touch production infrastructure: tailscale serve/funnel/up/down/set,
#      any incus command, state-changing systemctl/service, docker compose on any project not
#      named *-staging/*-preview (or without its own staging/preview override file), docker
#      stop/rm/exec/... on other containers, any docker run except a --rm, mount-free container
#      of the user-audit image mcr.microsoft.com/playwright/mcp that names no production port, gh workflow run/enable/disable, gh run rerun/cancel, ssh/scp/rsync to the
#      VMs (openclaw-ciaran 10.77.0.10, agents 10.10.164.x). These are human:decision items.
#   4. Shell commands that: push to main/master/staging in any form (refspecs, --all, --mirror,
#      --prune, -C <dir>, a bare push whose destination is protected), force-push, delete
#      protected branches, push without the loopkit pre-push lint gate installed, skip it
#      (--no-verify, commit -n, SKIP=, PRE_COMMIT_ALLOW_NO_CONFIG, GIT_CONFIG_*, core.hooksPath,
#      git aliases), open a PR (gh pr create) for a branch whose local head is not pushed,
#      merge PRs, write through gh api (POST/PUT/PATCH/DELETE, fields, GraphQL mutations),
#      print credentials or the environment (gh auth token, env, printenv, declare -p,
#      export -p, set, /proc/*/environ, os.environ, process.env), or reference the bot token.
#
# Commands inside bash -c / sh -c / bash <<< '...' / eval '...' / `... | sh` are checked like top-level ones.
# git -C, --git-dir and --work-tree are followed for push checks. Quoted git commit -m messages
# and the prose fields of agy orchestration tools (invoke_subagent, send_message, update_steps,
# toolSummary) are never inspected: only what is executed or written to disk is.
# Shell checks are best-effort pattern matches; see "Residual risk" in the skill's
# references/lint-and-hooks.md for what they cannot stop and which controls cover it.
#
# Fails closed: if this script crashes (exit code other than 0 or 2, e.g. jq missing or an
# unexpected error), the tool call is blocked, never allowed.
set -euo pipefail

SELF_DIR="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
GUARD_DONE=0
PAYLOAD=""

# shellcheck disable=SC2329  # called from the EXIT trap
fail_closed() {
  local reason="protect-config.sh failed (exit $1) and is failing closed; the tool call is blocked. Tell the human."
  GUARD_DONE=1
  if [[ "$PAYLOAD" == *'"toolCall"'* ]]; then
    printf '{"decision": "deny", "reason": "%s"}\n' "$reason"
    exit 0
  fi
  printf 'BLOCKED by protect-config.sh: %s\n' "$reason" >&2
  exit 2
}
# shellcheck disable=SC2329  # the EXIT trap
on_exit() {
  local rc=$?
  [ "$GUARD_DONE" -eq 1 ] || fail_closed "$rc"
}
trap on_exit EXIT

PAYLOAD="$(cat)"

if [ -z "$PAYLOAD" ]; then
  GUARD_DONE=1
  exit 0
fi

IS_AGY=0
if jq -e 'has("toolCall")' >/dev/null 2>&1 <<<"$PAYLOAD"; then
  IS_AGY=1
  TOOL_NAME="$(jq -r '.toolCall.name // ""' <<<"$PAYLOAD")"
  CMD_LINE="$(jq -r '.toolCall.args.CommandLine // .toolCall.args.command // ""' <<<"$PAYLOAD")"
  EDIT_TEXT="$(jq -r '[.toolCall.args // {} | .. | strings] | join("\n")' <<<"$PAYLOAD")"
else
  TOOL_NAME="$(jq -r '.tool_name // ""' <<<"$PAYLOAD")"
  CMD_LINE="$(jq -r '.tool_input.command // ""' <<<"$PAYLOAD")"
  EDIT_TEXT="$(jq -r '[.tool_input // {} | .. | strings] | join("\n")' <<<"$PAYLOAD")"
fi

deny() {
  local reason="$1"
  # GUARD_DONE is set only after the output is written: if jq fails here, fail_closed blocks.
  if [ "$IS_AGY" -eq 1 ]; then
    jq -n --arg reason "$reason" '{decision: "deny", reason: $reason}'
    GUARD_DONE=1
    exit 0
  else
    echo "BLOCKED by protect-config.sh: $reason" >&2
    jq -n --arg reason "$reason" '{decision: "block", reason: $reason}' || true
    GUARD_DONE=1
    exit 2
  fi
}

allow() {
  GUARD_DONE=1
  if [ "$IS_AGY" -eq 1 ]; then
    echo '{"decision": "allow"}'
  fi
  exit 0
}

AGENT_CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
[ -n "$AGENT_CWD" ] || AGENT_CWD="$PWD"

# normalise_path <path> [base]: expand ~ / $HOME, resolve relative paths against base (default:
# the agent's cwd), normalise ../ and follow symlinks (realpath -m never reads file contents).
normalise_path() {
  local p="$1" base="${2:-$AGENT_CWD}"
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
  [[ "$p" == /* ]] || p="$base/$p"
  realpath -m -- "$p" 2>/dev/null || printf '%s' "$p"
}

# --- 1. Sensitive paths ------------------------------------------------------
# .env-style basenames: .env, x.env, .env.local, x.env.prod (templates are allowed).
is_env_basename() {
  local b="$1"
  case "$b" in
    *.example|*.sample|*.template|*.dist) return 1 ;;
    .env|*.env|.env.*|*.env.*|.envrc) return 0 ;;
  esac
  return 1
}

is_sensitive_path() {
  local p
  [ -n "$1" ] || return 1
  p="$(normalise_path "$1")"
  is_env_basename "${p##*/}" && return 0
  case "$p" in
    "$HOME/homeserver/secrets"|"$HOME/homeserver/secrets/"*) return 0 ;;
    */.ssh|*/.ssh/*|*/.gnupg|*/.gnupg/*) return 0 ;;
    "$HOME/.config/gh"|"$HOME/.config/gh/"*) return 0 ;;
    */.git-credentials|*/.netrc|*/.pypirc|"$HOME/.docker/config.json") return 0 ;;
    "$HOME/.claude/.credentials.json"|"$HOME/.gemini/"*oauth*|"$HOME/.gemini/"*token*|"$HOME/.gemini/"*creds*) return 0 ;;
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

# glob_may_match_env <word>: the word is a glob (? * [) whose last part could match a .env
# file: .en?, .e*, *.en[v], prod.e?v. A shell glob only matches a leading dot written
# literally, so dotfile names count only for patterns starting with "."; other names need
# at least one of the letters e, n, v so that plain "*" or "*.*" stay allowed.
glob_may_match_env() {
  local w="${1##*/}" lit c
  [[ "$w" == *[?*[]* ]] || return 1
  lit="${w//[^A-Za-z]/}"
  if [[ "$w" == .* ]]; then
    for c in .env .envrc .env.local .env.production; do
      # shellcheck disable=SC2053  # $w is deliberately a pattern
      [[ "$c" == $w ]] && return 0
    done
  fi
  if [[ "$lit" == *[envENV]* ]]; then
    for c in prod.env app.env.local; do
      # shellcheck disable=SC2053
      [[ "$c" == $w ]] && return 0
    done
  fi
  return 1
}

# Directories whose contents are secret: searching or listing any of them, or a folder
# above them, from a search tool is forbidden (Glob on ~/homeserver lists secrets/).
SENSITIVE_ROOTS=("$HOME/homeserver/secrets" "$HOME/.ssh" "$HOME/.gnupg" "$HOME/.config/gh" /srv/prod)
is_sensitive_root_or_parent() {
  local p r
  [ -n "$1" ] || return 1
  p="$(normalise_path "$1" "${2:-$AGENT_CWD}")"
  p="${p%/}"
  [ -n "$p" ] || p=/
  for r in "${SENSITIVE_ROOTS[@]}"; do
    [[ "$r" == "$p" || "$r" == "$p"/* || "$p" == / ]] && return 0
  done
  return 1
}

command_touches_sensitive() {
  local c="$1" m top
  grep -qE 'homeserver/secrets' <<<"$c" && return 0
  if grep -qE 'homeserver' <<<"$c" && grep -qE '(^|[^[:alnum:]_.-])secrets([/[:space:]"'\'';|&)]|$)' <<<"$c"; then
    return 0
  fi
  grep -qE '(^|[^[:alnum:]_])\.(ssh|gnupg)([/[:space:]"'\'';|&)]|$)' <<<"$c" && return 0
  grep -qE '\.config/gh([/[:space:]"'\'';|&)]|$)' <<<"$c" && return 0
  grep -qE '\.env(rc)?([[:space:]"'\'';|&)<>]|$)' <<<"$c" && return 0
  # .env.<anything> except templates
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    is_env_basename "$m" && return 0
  done < <(grep -oE '\.env\.[[:alnum:]_.-]+' <<<"$c" || true)
  grep -qE '\.git-credentials|(^|[/[:space:]"'\''=])\.netrc|\.pypirc|\.docker/config\.json|\.claude/\.credentials\.json|oauth[-_](token|creds)|antigravity-oauth' <<<"$c" && return 0
  grep -qE '/srv/prod([/[:space:]"'\'';|&)<>*]|$)' <<<"$c" && return 0
  grep -qE '(^|[[:space:]"'\''=])/srv/?([[:space:]"'\'';|&)<>]|$)' <<<"$c" && return 0
  grep -qE '/proc/[^[:space:]]*/environ|/proc/[^[:space:]]*\*' <<<"$c" && return 0
  grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+auth[[:space:]]+token([^[:alnum:]_-]|$)' <<<"$c" && return 0
  # printenv / env used as a command (start of command, or after ; & | ( ` $( && ||)
  # shellcheck disable=SC2016
  grep -qE '(^|[;&|(`]|\$\()[[:space:]]*(sudo[[:space:]]+)?(/usr)?(/bin/)?(printenv|env)([[:space:]]*$|[[:space:]]*[;&|)`]|[[:space:]]+-[[:alnum:]-]*[[:space:]]*($|[;&|)`]))' <<<"$c" && return 0
  # shellcheck disable=SC2016
  grep -qE '(^|[^[:alnum:]_-])printenv([^[:alnum:]_-]|$)' <<<"$c" && return 0
  # Bot token variables: only loopkit/bot-merge.sh may use them.
  grep -qE '(GH_BOT_TOKEN|GITHUB_BOT_TOKEN)' <<<"$c" && return 0
  # Expanding any token / secret / password / API-key variable.
  grep -qE '\$\{?[A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|APIKEY)[A-Za-z0-9_]*' <<<"$c" && return 0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    top="${m#/srv/apps}"
    top="${top#/}"
    [[ -n "$top" && "$top" == *-staging ]] || return 0
  done < <(grep -oE '/srv/apps(/[^/[:space:]"'\'';|&)<>]*)?' <<<"$c" || true)
  return 1
}

# agy orchestration and UI tools carry only prose (prompts, messages, step titles): nothing in
# them is executed or written to disk, so they are never inspected. A subagent's own tool calls
# go through this hook like any other.
if [ "$IS_AGY" -eq 1 ]; then
  case "$TOOL_NAME" in
    invoke_subagent|send_message|update_steps|ask_question|manage_task|manage_subagents) allow ;;
  esac
fi

# Path-like arguments only (never file contents, so docs/compose files that merely
# mention these paths can still be read and edited).
if [ "$IS_AGY" -eq 1 ]; then
  PATH_ARGS="$(jq -r '
    ["CommandLine","command","Content","CodeContent","Replacement","ReplacementContent",
     "Target","TargetContent","ReplacementChunks","Instruction","Description","content",
     "new_string","old_string","Query","query","Pattern","pattern",
     "toolSummary","Prompt","prompt","Message","message","SystemPrompt","title","Title",
     "question","Question","options","Options","Summary","summary"] as $skip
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
    deny "Access to secrets, SSH/gh credentials, .env files, login tokens, or production data is forbidden: $arg"
  fi
  if [ -n "$arg" ] && glob_may_match_env "$arg"; then
    deny "A glob that can match .env files is forbidden: $arg"
  fi
done <<<"$PATH_ARGS"

# agy search tools take the glob in Pattern/Query; check those for .env globs only.
if [ "$IS_AGY" -eq 1 ]; then
  while IFS= read -r arg; do
    [ -n "$arg" ] || continue
    is_env_basename "${arg##*/}" && deny "Searching for .env files is forbidden: $arg"
    glob_may_match_env "$arg" && deny "A glob that can match .env files is forbidden: $arg"
  done < <(jq -r '.toolCall.args // {} | (.Pattern // empty), (.pattern // empty), (.Includes // empty | if type == "array" then .[] else . end)' <<<"$PAYLOAD" 2>/dev/null || true)
fi

# Search and list tools rooted at a secret folder or any folder above one (~/homeserver, ~, /).
is_search_tool() {
  case "$1" in
    Glob|Grep|LS|glob|list_dir|list_directory|find_by_name|grep_search|search_file_content|codebase_search) return 0 ;;
  esac
  return 1
}
if is_search_tool "$TOOL_NAME"; then
  if [ "$IS_AGY" -eq 1 ]; then
    ROOTS="$(jq -r '.toolCall.args // {} | (.SearchPath // empty), (.DirectoryPath // empty), (.SearchDirectory // empty), (.path // empty), (.dir_path // empty), (.Path // empty), (.AbsolutePath // empty)' <<<"$PAYLOAD")"
  else
    ROOTS="$(jq -r '.tool_input | .path // empty' <<<"$PAYLOAD")"
  fi
  [ -n "$ROOTS" ] || ROOTS="$AGENT_CWD"
  while IFS= read -r arg; do
    [ -n "$arg" ] || continue
    is_sensitive_root_or_parent "$arg" && deny "Searching or listing a folder that contains secrets is forbidden: $arg"
  done <<<"$ROOTS"
fi

# --- 2. Protected config / toolkit --------------------------------------------
is_protected_path() {
  local raw="${1#./}" p q
  p="$(normalise_path "$1")"
  case "$p" in
    "$HOME/work/loopkit"|"$HOME/work/loopkit/"*) return 0 ;;
    "$HOME/.gemini/config/skills/improvement-loop"|"$HOME/.gemini/config/skills/improvement-loop/"*) return 0 ;;
    "$HOME/.claude/skills/improvement-loop"|"$HOME/.claude/skills/improvement-loop/"*) return 0 ;;
  esac
  for q in "$raw" "$p"; do
    case "$q" in
      .github/*|*/.github/*|.github|*/.github) return 0 ;;
      .agents/hooks.json|*/.agents/hooks.json) return 0 ;;
      .claude/settings.json|*/.claude/settings.json|.claude/settings.local.json|*/.claude/settings.local.json) return 0 ;;
      .pre-commit-config.yaml|*/.pre-commit-config.yaml|.pre-commit-config.yml|*/.pre-commit-config.yml) return 0 ;;
      .git/hooks|.git/hooks/*|*/.git/hooks|*/.git/hooks/*|.git/config|*/.git/config|*/.git/worktrees/*/config*) return 0 ;;
      ruff.toml|*/ruff.toml|.ruff.toml|*/.ruff.toml) return 0 ;;
      mypy.ini|*/mypy.ini|.mypy.ini|*/.mypy.ini) return 0 ;;
      .bandit|*/.bandit|.bandit.yaml|*/.bandit.yaml|.bandit.yml|*/.bandit.yml) return 0 ;;
      .gitleaks.toml|*/.gitleaks.toml|.gitleaksignore|*/.gitleaksignore) return 0 ;;
      .hadolint.yaml|*/.hadolint.yaml|.hadolint.yml|*/.hadolint.yml) return 0 ;;
      .pylintrc|*/.pylintrc|.jscpd.json|*/.jscpd.json|.semgrep.yml|*/.semgrep.yml|.semgrep.yaml|*/.semgrep.yaml|.semgrepignore|*/.semgrepignore) return 0 ;;
      loopkit/*|*/loopkit/protect-config.sh) return 0 ;;
    esac
  done
  return 1
}

# pyproject.toml: agents may change dependencies and project metadata, but not lint, type or
# test settings. The edit is applied to a copy in memory and the [tool.<linter>] tables are
# compared before and after (so "strict = true" -> "strict = false" is caught even when the
# section header is not in old_string). This reads pyproject.toml itself, which is not secret.
# Prints: ok | deny | unknown (argument shape not recognised).
read -r -d '' PYPROJECT_PY <<'PY' || true
import json, sys, tomllib
LINT = ("ruff", "mypy", "bandit", "pylint", "pytest", "coverage", "pyright", "black", "isort",
        "semgrep", "flake8", "vulture", "codespell", "pydocstyle", "pip-audit", "jscpd", "pre-commit")
pl = json.load(sys.stdin)
args = (pl.get("toolCall") or {}).get("args") if "toolCall" in pl else pl.get("tool_input")
args = args if isinstance(args, dict) else {}
path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as f:
        before, exists = f.read(), True
except FileNotFoundError:
    before, exists = "", False

def lint_part(text):
    tool = tomllib.loads(text).get("tool", {})
    return {k: tool[k] for k in LINT if isinstance(tool, dict) and k in tool}

def edits():
    if isinstance(args.get("edits"), list):
        return [(e.get("old_string"), e.get("new_string"), bool(e.get("replace_all"))) for e in args["edits"]]
    if isinstance(args.get("ReplacementChunks"), list):
        return [(c.get("TargetContent"), c.get("ReplacementContent"), bool(c.get("AllowMultiple")))
                for c in args["ReplacementChunks"]]
    # Claude Code Edit, agy IDE replace_file_content, agy CLI edit_file.
    for o, n in (("old_string", "new_string"), ("TargetContent", "ReplacementContent"), ("Target", "Replacement")):
        if o in args:
            return [(args.get(o), args.get(n), bool(args.get("replace_all") or args.get("AllowMultiple")))]
    return None

def after():
    ed = edits()
    if ed is None:
        for k in ("content", "CodeContent", "Content"):
            if isinstance(args.get(k), str):
                return args[k]
        return None
    s = before
    for o, n, many in ed:
        if not isinstance(o, str) or not isinstance(n, str) or o == "" or o not in s:
            return None
        s = s.replace(o, n) if many else s.replace(o, n, 1)
    return s

new = after()
if new is None:
    print("unknown"); sys.exit()
if not exists:
    print("ok"); sys.exit()      # creating a new pyproject.toml (scaffolding) is allowed
try:
    old_lint = lint_part(before)
except Exception:
    print("unknown"); sys.exit()
try:
    new_lint = lint_part(new)
except Exception:
    print("deny"); sys.exit()    # the edit would leave invalid TOML
print("ok" if new_lint == old_lint else "deny")
PY

pyproject_edit_reason() {
  local verdict
  REASON="Changing lint, type-check or test settings ([tool.ruff], [tool.mypy], strict, ignores, ...) in pyproject.toml is forbidden"
  verdict="$(python3 -I -c "$PYPROJECT_PY" "$1" <<<"$PAYLOAD" 2>/dev/null)" || return 0
  case "$verdict" in
    ok) return 1 ;;
    unknown)
      # Unrecognised edit shape: fall back to a text check of everything the tool was given.
      grep -qiE '\[tool\.|strict|disallow_|warn_|ignore|select|disable|exclude|skips|fail_under|addopts|per-file|max-' <<<"$EDIT_TEXT" && return 0
      return 1 ;;
  esac
  return 0
}

# Tools that only read. Every other tool (including unknown agy tools) is treated as
# a possible write and checked against the protected paths.
is_read_only_tool() {
  case "$1" in
    Read|Glob|Grep|LS|WebFetch|WebSearch|TodoWrite|Task|Agent|ToolSearch) return 0 ;;
    # agy CLI and IDE read-only tools
    read_file|read_many_files|view_file|view_file_outline|view_code_item|list_dir|list_directory|glob|grep_search|search_file_content|find_by_name|codebase_search|read_url_content|search_web|web_fetch|read_terminal|command_status) return 0 ;;
    run_command|run_shell_command|Bash) return 0 ;;  # shell is checked separately below
  esac
  return 1
}

if ! is_read_only_tool "$TOOL_NAME"; then
  while IFS= read -r arg; do
    [ -n "$arg" ] || continue
    if is_protected_path "$arg"; then
      deny "Editing protected CI, lint/type-check, pre-commit, git hook, hook config, loopkit or the improvement-loop skill is forbidden: $arg"
    fi
    if [[ "$arg" == "pyproject.toml" || "$arg" == */pyproject.toml ]]; then
      pyproject_edit_reason "$(normalise_path "$arg")" && deny "$REASON: $arg"
    fi
  done <<<"$PATH_ARGS"
fi

[ -n "$CMD_LINE" ] || allow

# --- 3. Shell commands ---------------------------------------------------------
PROT_RE='(^|/)\.github(/|$)|ruff\.toml$|mypy\.ini$|(^|/)\.bandit|\.gitleaks(\.toml|ignore)$|\.hadolint\.ya?ml$|\.pylintrc$|\.jscpd\.json$|\.semgrep(\.ya?ml|ignore)$|\.agents/hooks\.json$|\.claude/settings(\.local)?\.json$|\.pre-commit-config\.ya?ml$|(^|/)\.git/(hooks(/|$)|config$|worktrees/[^/]+/config)|(^|/)loopkit(/|$)|skills/improvement-loop(/|$)|(^|/)pyproject\.toml$'
# Same, but unanchored, for scanning whole command lines (inline interpreter code, xargs input).
PROT_TEXT_RE='\.github/|\.github([[:space:]"'\'']|$)|ruff\.toml|mypy\.ini|\.bandit|\.gitleaks|\.hadolint\.ya?ml|\.pylintrc|\.semgrep|hooks\.json|settings(\.local)?\.json|\.pre-commit-config|\.git/hooks|\.git/config|work/loopkit|(^|[^[:alnum:]_-])loopkit/|skills/improvement-loop'
INFRA_MSG="can affect production and needs the human: open a needs-human + human:decision issue instead."

arg_is_protected() {
  local a="$1"
  [ -n "$a" ] || return 1
  grep -qE "$PROT_RE" <<<"$a" && return 0
  is_protected_path "$a"
}

is_loop_env_name() {
  local n="$1"
  [[ "$n" == *-staging || "$n" == *-preview || "$n" == *-staging-* || "$n" == *-preview-* ]]
}

is_protected_branch() {
  local b="${1#refs/heads/}"
  b="${b#heads/}"
  [[ "$b" == main || "$b" == master || "$b" == staging ]]
}

# Is loopkit's pre-push hook (make lint before every push) installed in the repo at $1?
lint_gate_installed() {
  local hooks want got
  hooks="$(git -C "$1" rev-parse --path-format=absolute --git-path hooks 2>/dev/null)" || return 1
  want="$(realpath -e "$SELF_DIR/pre-push" 2>/dev/null)" || return 1
  got="$(realpath -e "$hooks/pre-push" 2>/dev/null)" || return 1
  [ "$got" = "$want" ] && return 0
  cmp -s "$hooks/pre-push" "$want"
}
LINT_GATE_MSG="the loopkit lint gate is not installed in this repo (its pre-push hook runs make lint before every push). Ask the human to run: $SELF_DIR/install-git-hooks.sh"

# parse_segment <segment>: splits one simple command into words (quotes and backslashes
# removed), skips assignments and wrapper prefixes (sudo, command, exec, nohup, time, nice,
# timeout, stdbuf, env, xargs, eval, if/then/do, ...), and sets CMD (basename), ARGS,
# SEG_ENV (assignments), SEG_XARGS, SEG_ENVDUMP. Returns 1 for an empty segment or a comment.
parse_segment() {
  local seg="$1" k i=0 n x
  W=()
  ARGS=()
  CMD=""
  SEG_ENV=()
  SEG_XARGS=0
  SEG_ENVDUMP=0
  set -f
  read -r -a W <<<"$seg" || true
  set +f
  n="${#W[@]}"
  [ "$n" -gt 0 ] || return 1
  [[ "${W[0]}" == \#* ]] && return 1
  for k in "${!W[@]}"; do W[k]="${W[k]//[\"\'\\]/}"; done
  while [ "$i" -lt "$n" ]; do
    x="${W[$i]}"
    if [[ "$x" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      SEG_ENV+=("$x"); i=$((i + 1)); continue
    fi
    case "${x##*/}" in
      sudo|doas)
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do
          case "${W[$i]}" in -u|-g|-h|-p|-C|-U|-r|-t|-D|-R|-T) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        done ;;
      command|builtin|exec|nohup|time|setsid|unbuffer|chronic|eval|then|do|else|elif|if|while|until|'!'|'{'|'}'|'(')
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do i=$((i + 1)); done ;;
      nice|ionice)
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do
          case "${W[$i]}" in -n|-c|-p|--adjustment|--class|--classdata) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        done ;;
      timeout)
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do
          case "${W[$i]}" in -s|-k|--signal|--kill-after) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        done
        i=$((i + 1)) ;;  # the duration
      stdbuf)
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do
          case "${W[$i]}" in -i|-o|-e) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        done ;;
      env)
        i=$((i + 1))
        while [ "$i" -lt "$n" ]; do
          case "${W[$i]}" in
            -u|--unset|-C|--chdir|-S|--split-string) i=$((i + 2)) ;;
            -*) i=$((i + 1)) ;;
            *=*) SEG_ENV+=("${W[$i]}"); i=$((i + 1)) ;;
            *) break ;;
          esac
        done
        [ "$i" -lt "$n" ] || SEG_ENVDUMP=1 ;;
      xargs)
        SEG_XARGS=1
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [[ "${W[$i]}" == -* ]]; do
          case "${W[$i]}" in -I|-L|-n|-P|-d|-E|-s|-a|--max-args|--max-procs|--delimiter|--arg-file) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        done ;;
      *) break ;;
    esac
  done
  if [ "$i" -ge "$n" ]; then
    [ "$SEG_ENVDUMP" -eq 1 ] && { CMD="env"; return 0; }
    [ "${#SEG_ENV[@]}" -gt 0 ] && return 0
    return 1
  fi
  CMD="${W[$i]##*/}"
  ARGS=("${W[@]:$((i + 1))}")
  return 0
}

nonopt_protected() {  # any non-option argument is a protected path?
  local a
  for a in "$@"; do [[ "$a" == -* ]] || ! arg_is_protected "$a" || return 0; done
  return 1
}

git_config_key_forbidden() {
  local k="${1,,}"
  [[ "$k" == core.hookspath || "$k" == core.fsmonitor || "$k" == alias.* || "$k" == include.* || "$k" == includeif.* \
    || "$k" =~ ^remote\..+\.(push|mirror|receivepack)$ ]]
}

# push_reason <dir> <push args...>
push_reason() {
  local dir="$1" x r src dst del=0 cur
  shift
  local -a p=("$@") pos=()
  local k=0 n="${#p[@]}"
  while [ "$k" -lt "$n" ]; do
    x="${p[$k]}"
    case "$x" in
      --no-verify) REASON="git push --no-verify skips the lint gate; fix the lint instead."; return 0 ;;
      --all|--branches|--mirror|--prune) REASON="git push $x can push or delete main/staging; push one feature branch by name."; return 0 ;;
      --force*) REASON="Force-pushing is forbidden."; return 0 ;;
      --receive-pack*|--exec*) REASON="git push $x is forbidden."; return 0 ;;
      --delete) del=1 ;;
      -o|--push-option|--repo) k=$((k + 1)) ;;
      --*) ;;
      -*) [[ "$x" == *f* ]] && { REASON="Force-pushing is forbidden."; return 0; }
          [[ "$x" == *d* ]] && del=1 ;;
      *) pos+=("$x") ;;
    esac
    k=$((k + 1))
  done
  cur="$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [ "${#pos[@]}" -le 1 ]; then
    # No refspec: the destination comes from the branch's push config.
    dst="$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{push}' 2>/dev/null || true)"
    dst="${dst#*/}"
    if is_protected_branch "$cur" || is_protected_branch "$dst"; then
      REASON="Pushing while on ${cur:-?} (destination ${dst:-$cur}) is forbidden; create a branch and open a PR."; return 0
    fi
    if git -C "$dir" config --get-regexp '^remote\..*\.(push|mirror)$' >/dev/null 2>&1; then
      REASON="This repo has custom remote.*.push / mirror config; push an explicit feature branch refspec."; return 0
    fi
  fi
  for r in "${pos[@]:1}"; do
    [[ "$r" == +* ]] && { REASON="Force-pushing is forbidden."; return 0; }
    if [[ "$r" == *:* ]]; then src="${r%%:*}"; dst="${r#*:}"; else src="$r"; dst="$r"; fi
    [[ "$dst" == *'*'* ]] && { REASON="Wildcard refspecs are forbidden in git push."; return 0; }
    if [[ "$dst" == HEAD || "$dst" == @ ]] || { [[ "$r" != *:* ]] && [[ "$src" == HEAD || "$src" == @ ]]; }; then dst="$cur"; fi
    if is_protected_branch "$dst"; then
      if [ "$del" -eq 1 ] || [ -z "$src" ]; then
        REASON="Deleting main/master/staging is forbidden."
      else
        REASON="Pushing to main/master/staging is forbidden; open a PR (feature -> staging is merged by loopkit/bot-merge.sh)."
      fi
      return 0
    fi
  done
  if ! lint_gate_installed "$dir"; then
    REASON="git push is blocked: $LINT_GATE_MSG"; return 0
  fi
  return 1
}

# git_reason <dir>: ARGS holds the arguments after "git". -C, --git-dir and --work-tree (both
# "--opt <path>" and "--opt=<path>") update the repo the checks run against; push checks run
# against every repo the command could mean (the -C dir, the --git-dir and the --work-tree).
git_reason() {
  local dir="$1" x k=0 n sub cfg gitdir="" worktree="" d
  local -a a=("${ARGS[@]}") rest dirs
  n="${#a[@]}"
  while [ "$k" -lt "$n" ]; do
    x="${a[$k]}"
    case "$x" in
      -C) dir="$(normalise_path "${a[$((k + 1))]:-.}" "$dir")"; k=$((k + 2)) ;;
      --git-dir) gitdir="$(normalise_path "${a[$((k + 1))]:-.}" "$dir")"; k=$((k + 2)) ;;
      --git-dir=*) gitdir="$(normalise_path "${x#--git-dir=}" "$dir")"; k=$((k + 1)) ;;
      --work-tree) worktree="$(normalise_path "${a[$((k + 1))]:-.}" "$dir")"; k=$((k + 2)) ;;
      --work-tree=*) worktree="$(normalise_path "${x#--work-tree=}" "$dir")"; k=$((k + 1)) ;;
      -c) cfg="${a[$((k + 1))]:-}"
          git_config_key_forbidden "${cfg%%=*}" && { REASON="git -c ${cfg%%=*} is forbidden (it can bypass hooks or redirect pushes)."; return 0; }
          k=$((k + 2)) ;;
      -c*) git_config_key_forbidden "${x#-c}" && { REASON="git ${x%%=*} is forbidden."; return 0; }
           k=$((k + 1)) ;;
      --config-env*) REASON="git --config-env is forbidden."; return 0 ;;
      --namespace|--exec-path|--super-prefix) k=$((k + 2)) ;;
      -*) k=$((k + 1)) ;;
      *) break ;;
    esac
  done
  sub="${a[$k]:-}"
  rest=("${a[@]:$((k + 1))}")
  for x in "${rest[@]}"; do
    [ "$x" = --no-verify ] && { REASON="git $sub --no-verify skips the lint gate; fix the lint instead."; return 0; }
  done
  case "$sub" in
    push)
      dirs=("$dir")
      [ -n "$gitdir" ] && dirs=("$gitdir")
      [ -n "$worktree" ] && dirs+=("$worktree")
      for d in "${dirs[@]}"; do push_reason "$d" "${rest[@]}" && return 0; done ;;
    commit)
      local prev=""
      for x in "${rest[@]}"; do
        if [[ "$x" =~ ^-[A-Za-z]+$ ]] && [[ ! "$prev" =~ ^(-m|-F|-c|-C|--message|--file|--author|--date|--fixup|--squash)$ ]]; then
          local flags="${x#-}"
          flags="${flags%%[mFcC]*}"
          [[ "$flags" == *n* ]] && { REASON="git commit -n skips the pre-commit hook; fix the lint instead."; return 0; }
        fi
        prev="$x"
      done ;;
    config)
      local reading=0 key=""
      for x in "${rest[@]}"; do
        case "$x" in --get*|--list|-l|get|list) reading=1 ;; -*) ;; *) [ -n "$key" ] || key="$x"; git_config_key_forbidden "$x" && key="!$x" ;; esac
      done
      if [[ "$key" == !* ]] && [ "$reading" -eq 0 ]; then
        REASON="git config ${key#!} is forbidden (hooks path, aliases, push refspecs and includes can bypass the guard)."; return 0
      fi ;;
    checkout|restore|rm|mv)
      nonopt_protected "${rest[@]}" && { REASON="git $sub on protected files is forbidden."; return 0; } ;;
    apply|am)
      nonopt_protected "${rest[@]}" && { REASON="git $sub on protected files is forbidden."; return 0; }
      for x in "${rest[@]}"; do
        [[ "$x" == -* ]] && continue
        x="$(normalise_path "$x" "$dir")"
        if [ -f "$x" ] && grep -qE "^(\+\+\+|---|diff --git) .*($PROT_TEXT_RE|pyproject\.toml)" "$x" 2>/dev/null; then
          REASON="git $sub of a patch that changes protected files is forbidden."; return 0
        fi
      done ;;
  esac
  return 1
}

# gh_api_reason: ARGS holds the arguments after "gh api". Only reads are allowed.
gh_api_reason() {
  local method="" fields=0 input=0 endpoint="" x k=0 n
  local -a a=("${ARGS[@]:1}")
  n="${#a[@]}"
  while [ "$k" -lt "$n" ]; do
    x="${a[$k]}"
    case "$x" in
      -X|--method) method="${a[$((k + 1))]:-}"; k=$((k + 2)); continue ;;
      -X*) method="${x#-X}" ;;
      --method=*) method="${x#--method=}" ;;
      -f|-F|--field|--raw-field) fields=1; [[ "${a[$((k + 1))]:-}" == query=@* ]] && input=1; k=$((k + 2)); continue ;;
      -f*|-F*|--field=*|--raw-field=*) fields=1 ;;
      --input) input=1; k=$((k + 2)); continue ;;
      --input=*) input=1 ;;
      -H|--header|-q|--jq|-t|--template|--hostname|--cache|-p|--preview) k=$((k + 2)); continue ;;
      -*) ;;
      *) [ -n "$endpoint" ] || endpoint="$x" ;;
    esac
    k=$((k + 1))
  done
  method="${method^^}"
  if [ "$endpoint" = graphql ]; then
    if [ "$input" -eq 1 ] || grep -qiE '(^|[^[:alnum:]_])mutation([^[:alnum:]_]|$)' <<<"${ARGS[*]}"; then
      REASON="gh api graphql mutations are forbidden (only reads are allowed; use gh pr/issue commands)."; return 0
    fi
    return 1
  fi
  if [ -n "$method" ] && [ "$method" != GET ] && [ "$method" != HEAD ]; then
    REASON="gh api -X $method is forbidden: agents only read through gh api (use gh pr/issue commands, or loopkit/bot-merge.sh to merge)."; return 0
  fi
  if [ -z "$method" ] && { [ "$fields" -eq 1 ] || [ "$input" -eq 1 ]; }; then
    REASON="gh api with -f/-F/--input sends a POST, which is forbidden (add -X GET for a read with query parameters)."; return 0
  fi
  return 1
}

# gh_pr_create_reason <dir>: the PR's head branch must have been pushed (through the
# pre-push lint gate) with the same commit as the local branch.
gh_pr_create_reason() {
  local dir="$1" head="" x k=0 n l r
  local -a a=("${ARGS[@]:2}")
  n="${#a[@]}"
  while [ "$k" -lt "$n" ]; do
    x="${a[$k]}"
    case "$x" in
      -H|--head) head="${a[$((k + 1))]:-}"; k=$((k + 1)) ;;
      --head=*) head="${x#--head=}" ;;
    esac
    k=$((k + 1))
  done
  head="${head##*:}"
  # staging -> main promotion PR: staging only ever receives Gate-1-checked squash merges.
  [ "$head" = staging ] && return 1
  if ! lint_gate_installed "$dir"; then
    REASON="gh pr create is blocked: $LINT_GATE_MSG"; return 0
  fi
  [ -n "$head" ] || head="$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [ -z "$head" ] || is_protected_branch "$head"; then
    REASON="gh pr create needs a feature branch (current: ${head:-detached HEAD})."; return 0
  fi
  l="$(git -C "$dir" rev-parse --verify -q "refs/heads/$head^{commit}" 2>/dev/null || true)"
  r="$(git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$head^{commit}" 2>/dev/null || true)"
  if [ -z "$l" ] || [ "$l" != "$r" ]; then
    REASON="gh pr create is blocked: push $head first (git push runs make lint through the pre-push hook); origin/$head does not match the local branch."; return 0
  fi
  return 1
}

# docker run / create: allowed ONLY for the user-audit browser image, as a throwaway container:
#   docker run --rm [--network host] [--entrypoint node|sh] mcr.microsoft.com/playwright/mcp[:tag] ...
# No mounts of any kind, no devices, no extra privileges or host namespaces, no env files, no
# joining another container's network, and no production port (808N / 908N) anywhere in the
# command. Every other image is denied.
PW_IMAGE_RE='^mcr\.microsoft\.com/playwright/mcp(:[A-Za-z0-9._-]+|@sha256:[0-9a-f]{64})?$'
docker_run_reason() {  # <full command> <args after run/create...>
  local full="$1" x k=0 n v img="" rm=0
  shift
  local -a a=("$@")
  n="${#a[@]}"
  while [ "$k" -lt "$n" ]; do
    x="${a[$k]}"
    case "$x" in
      --rm|--rm=true) rm=1 ;;
      -v|-v*|--volume|--volume=*|--mount|--mount=*|--volumes-from|--volumes-from=*|--tmpfs|--tmpfs=*)
        REASON="docker run with a mount (${x%%=*}) is forbidden; the user-audit container takes no mounts."; return 0 ;;
      --privileged|--privileged=*|--device|--device=*|--device-cgroup-rule*|--gpus|--gpus=*|--cap-add|--cap-add=*|--security-opt|--security-opt=*|--env-file|--env-file=*|--link|--link=*)
        REASON="docker run ${x%%=*} is forbidden."; return 0 ;;
      --pid|--ipc|--uts|--userns|--cgroupns|--pid=*|--ipc=*|--uts=*|--userns=*|--cgroupns=*)
        v="${x#*=}"; [ "$v" = "$x" ] && { v="${a[$((k + 1))]:-}"; k=$((k + 1)); }
        [ "$v" = host ] && { REASON="docker run ${x%%=*} host is forbidden."; return 0; } ;;
      --network|--net|--network=*|--net=*)
        v="${x#*=}"; [ "$v" = "$x" ] && { v="${a[$((k + 1))]:-}"; k=$((k + 1)); }
        [[ "$v" =~ ^(host|bridge|none|default)$ ]] || { REASON="docker run --network $v is forbidden (host, bridge or none only)."; return 0; } ;;
      --*=*) ;;
      -e|--env|-w|--workdir|-u|--user|--name|--entrypoint|-p|--publish|--shm-size|-m|--memory|--cpus|--platform|-h|--hostname|--add-host|--dns|-l|--label|--stop-signal|--stop-timeout|--pull|--log-driver|--log-opt|--restart|--ulimit|--cidfile|--expose|-a|--attach|--detach-keys|--group-add|--pids-limit|--sysctl|--init-path|--health-cmd|--mac-address|--ip|--ip6)
        k=$((k + 1)) ;;
      -*) ;;
      *) img="$x"; break ;;
    esac
    k=$((k + 1))
  done
  if ! [[ "$img" =~ $PW_IMAGE_RE ]]; then
    REASON="docker run is allowed only for the user-audit image mcr.microsoft.com/playwright/mcp (got '${img:-no image}'); other containers need the human."; return 0
  fi
  [ "$rm" -eq 1 ] || { REASON="docker run of the user-audit image needs --rm (a throwaway container)."; return 0; }
  if grep -qE ':(808|908)[0-9]([^0-9]|$)' <<<"$full"; then
    REASON="The user audit must not touch production (port 808N/908N); use the preview (818N) or staging (828N) URL."; return 0
  fi
  return 1
}

# docker / docker compose on the host: only *-staging / *-preview projects and containers.
docker_reason() {  # <full command>
  local full="$1" x k=0 n sub="" proj="" skip=0 files="" a
  local -a d=("${ARGS[@]}")
  for a in "${SEG_ENV[@]}"; do
    [[ "$a" == COMPOSE_PROJECT_NAME=* ]] && proj="${a#COMPOSE_PROJECT_NAME=}"
    [[ "$a" == COMPOSE_FILE=* ]] && files="$files ${a#COMPOSE_FILE=}"
  done
  if [ "$CMD" = docker ] && [ "${d[0]:-}" != compose ]; then
    [ "${d[0]:-}" = container ] && d=("${d[@]:1}")
    sub="${d[0]:-}"
    case "$sub" in
      run|create) docker_run_reason "$full" "${d[@]:1}" && return 0 ;;
      stop|kill|rm|restart|update|rename|pause|unpause|start|exec|cp|commit)
        local names=0
        n="${#d[@]}"; k=1
        while [ "$k" -lt "$n" ]; do
          x="${d[$k]}"
          case "$x" in
            -t|--time|-s|--signal|-e|--env|-u|--user|-w|--workdir|--env-file|--detach-keys) k=$((k + 2)); continue ;;
            -*) k=$((k + 1)); continue ;;
          esac
          names=1
          [ "$sub" = cp ] && x="${x%%:*}"
          is_loop_env_name "$x" || { REASON="'docker $sub $x' $INFRA_MSG"; return 0; }
          [[ "$sub" == exec || "$sub" == cp || "$sub" == commit ]] && break
          k=$((k + 1))
        done
        [ "$names" -eq 1 ] || { REASON="'docker $sub' without explicit *-staging/*-preview container names $INFRA_MSG"; return 0; } ;;
      system|volume|network)
        case "${d[1]:-}" in
          prune) REASON="'docker $sub prune' $INFRA_MSG"; return 0 ;;
          rm) for x in "${d[@]:2}"; do [[ "$x" == -* ]] || is_loop_env_name "$x" || { REASON="'docker $sub rm $x' $INFRA_MSG"; return 0; }; done ;;
        esac ;;
    esac
    return 1
  fi
  [ "$CMD" = docker ] && d=("${d[@]:1}")
  for x in "${d[@]}"; do
    if [ "$skip" = proj ]; then proj="$x"; skip=0; continue; fi
    if [ "$skip" = file ]; then files="$files $x"; skip=0; continue; fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$x" in
      -p|--project-name) skip=proj ;;
      --project-name=*) proj="${x#--project-name=}" ;;
      -f|--file) skip="file" ;;
      --file=*) files="$files ${x#--file=}" ;;
      --project-directory|--env-file|--profile|--ansi|--progress|--parallel) skip=1 ;;
      -*) ;;
      *) sub="$x"; break ;;
    esac
  done
  case "$sub" in
    ''|ps|ls|logs|config|images|top|version|port|events) return 1 ;;
  esac
  if [ -z "$proj" ] || ! is_loop_env_name "$proj"; then
    REASON="'docker compose $sub on project '${proj:-<folder name>}'' $INFRA_MSG"; return 0
  fi
  if [[ "$sub" == up || "$sub" == run || "$sub" == create ]]; then
    local want=staging
    [[ "$proj" == *-preview* ]] && want=preview
    if [[ "$files" != *"$want"* ]]; then
      REASON="'docker compose $sub' for $proj needs its compose.$want.yaml override (-f compose.yaml -f compose.$want.yaml); without it, production's container name, port and data folder are reused. $INFRA_MSG"; return 0
    fi
  fi
  return 1
}

VM_RE='(^|[@=:,/])(10\.77\.0\.10|openclaw-ciaran|agents|10\.10\.164\.[0-9]{1,3})([:,/]|$)'

# segment_reason <full command> <dir>: checks the segment parsed by parse_segment; sets REASON.
segment_reason() {
  local full="$1" dir="$2" a sub
  REASON=""
  case "$CMD" in
    '') return 1 ;;
    env) [ "$SEG_ENVDUMP" -eq 1 ] && { REASON="Printing the environment (env) is forbidden."; return 0; } ;;
    printenv) REASON="Printing the environment (printenv) is forbidden."; return 0 ;;
    declare|typeset|export|readonly|local)
      if [ "${#ARGS[@]}" -eq 0 ] || printf '%s\n' "${ARGS[@]}" | grep -qE '^-[A-Za-z]*p'; then
        REASON="Printing variables ($CMD ${ARGS[*]:-}) is forbidden."; return 0
      fi
      if ! printf '%s\n' "${ARGS[@]}" | grep -qvE '^-'; then
        REASON="Printing variables ($CMD ${ARGS[*]}) is forbidden."; return 0
      fi ;;
    set) [ "${#ARGS[@]}" -eq 0 ] && { REASON="Printing all variables (set) is forbidden."; return 0; } ;;
    compgen) printf '%s\n' "${ARGS[@]}" | grep -qxE -- '-[ve]|-A|variable|export' && { REASON="Listing variables (compgen) is forbidden."; return 0; } ;;
    python*|pypy*|node|nodejs|ruby|perl|php|bun|deno|lua|Rscript|osascript)
      # shellcheck disable=SC2016  # literal $ENV{ in Perl code
      if grep -qE 'os\.environ|os\.getenv|getenv\(|environ\[|process\.env|(^|[^[:alnum:]_])ENV(\[|\.|\{)|\$ENV\{|%ENV|Deno\.env|Bun\.env' <<<"$full"; then
        REASON="Reading the environment from $CMD is forbidden."; return 0
      fi
      if [ "${#ARGS[@]}" -eq 0 ] || printf '%s\n' "${ARGS[@]}" | grep -qxE -- '-c|-e|-E|-|-p|-r|--eval|--print' || [[ "$full" == *'<<'* ]]; then
        if grep -qE "$PROT_TEXT_RE" <<<"$full"; then
          REASON="Inline $CMD code that names protected CI, lint, hook, loopkit or skill files is forbidden."; return 0
        fi
      fi
      if grep -qE 'pyproject\.toml' <<<"$full" \
        && grep -qE "write|open\\([^)]*['\"][wax+]|replace\\(|rename|remove|unlink|shutil|toml(lib|_w|kit)?\\.dump|>[[:space:]]*pyproject" <<<"$full"; then
        REASON="$CMD code that writes pyproject.toml is forbidden (lint and type settings live there)."; return 0
      fi
      if [ "$CMD" = perl ] && printf '%s\n' "${ARGS[@]}" | grep -qE '^-[[:alnum:]]*i'; then
        nonopt_protected "${ARGS[@]}" && { REASON="perl -i on protected files is forbidden."; return 0; }
      fi ;;
    rm|rmdir|unlink|shred|chmod|chown|chgrp|truncate|touch|tee|mv|chattr|setfacl|mkdir)
      nonopt_protected "${ARGS[@]}" && { REASON="$CMD on protected files is forbidden."; return 0; }
      [ "$CMD" = mv ] && { cp_target_reason && return 0; } ;;
    cp|install|ln|rsync|link)
      cp_target_reason && return 0
      if [ "$CMD" = rsync ]; then
        for a in "${ARGS[@]}"; do
          grep -qE "$VM_RE" <<<"$a" && { REASON="'rsync' to a VM (openclaw-ciaran 10.77.0.10 or agents) $INFRA_MSG"; return 0; }
        done
      fi
      if [ "$CMD" = ln ] || [ "$CMD" = link ]; then
        nonopt_protected "${ARGS[@]}" && { REASON="Linking to or from protected files is forbidden."; return 0; }
      elif [ "${#ARGS[@]}" -gt 0 ] && arg_is_protected "${ARGS[$((${#ARGS[@]} - 1))]}"; then
        REASON="$CMD onto protected files is forbidden."; return 0
      fi ;;
    sed)
      if printf '%s\n' "${ARGS[@]}" | grep -qE '^(-[[:alnum:]]*i|--in-place)'; then
        nonopt_protected "${ARGS[@]}" && { REASON="sed -i on protected files is forbidden."; return 0; }
      fi ;;
    awk|gawk)
      if printf '%s\n' "${ARGS[@]}" | grep -qE '^(inplace|-iinplace|--include=inplace)$'; then
        nonopt_protected "${ARGS[@]}" && { REASON="awk -i inplace on protected files is forbidden."; return 0; }
      fi ;;
    dd)
      for a in "${ARGS[@]}"; do [[ "$a" != of=* ]] || ! arg_is_protected "${a#of=}" || { REASON="dd onto protected files is forbidden."; return 0; }; done ;;
    find)
      if printf '%s\n' "${ARGS[@]}" | grep -qxE -- '-delete|-exec|-execdir|-ok|-okdir|-fprint.*'; then
        nonopt_protected "${ARGS[@]}" && { REASON="find -delete/-exec on protected files is forbidden."; return 0; }
      fi ;;
    patch)
      grep -qE "$PROT_TEXT_RE|pyproject\.toml" <<<"$full" && { REASON="patch on protected files (or pyproject.toml) is forbidden."; return 0; } ;;
    git) git_reason "$dir" && return 0 ;;
    pre-commit)
      case "${ARGS[0]:-}" in
        install|uninstall|autoupdate|migrate-config|init-templatedir|install-hooks)
          REASON="pre-commit ${ARGS[0]} changes the lint gate; the human runs loopkit/install-git-hooks.sh."; return 0 ;;
      esac ;;
    gh)
      case "${ARGS[0]:-}" in
        api) gh_api_reason && return 0 ;;
        workflow) [[ "${ARGS[1]:-}" =~ ^(run|enable|disable)$ ]] && { REASON="'gh workflow ${ARGS[1]}' $INFRA_MSG"; return 0; } ;;
        run) [[ "${ARGS[1]:-}" =~ ^(rerun|cancel|delete)$ ]] && { REASON="'gh run ${ARGS[1]}' $INFRA_MSG"; return 0; } ;;
        auth) [[ "${ARGS[1]:-}" =~ ^(login|logout|refresh|switch|token|setup-git)$ ]] && { REASON="gh auth ${ARGS[1]} is forbidden."; return 0; } ;;
        ssh-key|gpg-key) [[ "${ARGS[1]:-}" =~ ^(add|delete)$ ]] && { REASON="gh ${ARGS[0]} ${ARGS[1]} is forbidden."; return 0; } ;;
        pr) [ "${ARGS[1]:-}" = create ] && gh_pr_create_reason "$dir" && return 0 ;;
      esac ;;
    docker|docker-compose|podman) docker_reason "$full" && return 0 ;;
    incus|lxc) REASON="'incus' $INFRA_MSG"; return 0 ;;
    tailscale)
      case "${ARGS[0]:-}" in
        serve|funnel) [ "${ARGS[1]:-}" = status ] || { REASON="'tailscale ${ARGS[0]}' $INFRA_MSG"; return 0; } ;;
        up|down|set|logout|cert|login|switch) REASON="'tailscale ${ARGS[0]}' $INFRA_MSG"; return 0 ;;
      esac ;;
    systemctl|service)
      sub=""
      for a in "${ARGS[@]}"; do [[ "$a" == -* ]] && continue; sub="$a"; break; done
      [ "$CMD" = service ] && sub="${ARGS[1]:-}"
      case "$sub" in
        ''|status|is-active|is-enabled|is-failed|list-units|list-unit-files|list-timers|list-sockets|show|cat|help) ;;
        *) REASON="'$CMD $sub' $INFRA_MSG"; return 0 ;;
      esac ;;
    pkill|killall)
      grep -qiE 'tailscale|docker|containerd|incus|lxd|runner|qemu' <<<"${ARGS[*]:-}" && { REASON="'$CMD ${ARGS[*]}' $INFRA_MSG"; return 0; } ;;
    ssh|scp|sftp|mosh|sshpass|autossh|ssh-copy-id)
      for a in "${ARGS[@]}"; do
        grep -qE "$VM_RE" <<<"$a" && { REASON="'$CMD' to a VM (openclaw-ciaran 10.77.0.10 or agents) $INFRA_MSG"; return 0; }
      done ;;
  esac
  # xargs feeding a mutating command: the targets come from stdin, so check the whole line.
  if [ "$SEG_XARGS" -eq 1 ] && [[ "$CMD" =~ ^(rm|rmdir|unlink|shred|chmod|chown|truncate|touch|tee|mv|cp|install|ln|sed|perl|dd)$ ]] \
    && grep -qE "$PROT_TEXT_RE" <<<"$full"; then
    REASON="xargs $CMD with protected files is forbidden."; return 0
  fi
  return 1
}

cp_target_reason() {  # cp/mv/install -t DIR / --target-directory=DIR
  local k=0 n="${#ARGS[@]}" x t=""
  while [ "$k" -lt "$n" ]; do
    x="${ARGS[$k]}"
    case "$x" in
      -t|--target-directory) t="${ARGS[$((k + 1))]:-}" ;;
      --target-directory=*) t="${x#--target-directory=}" ;;
      -t*) t="${x#-t}" ;;
    esac
    k=$((k + 1))
  done
  if [ -n "$t" ] && arg_is_protected "$t"; then REASON="$CMD -t into protected files is forbidden."; return 0; fi
  return 1
}

# Redirect targets (> file, >> file) that are protected.
redirect_reason() {
  local a
  while IFS= read -r a; do
    a="${a//[\"\']/}"
    [ -n "$a" ] && arg_is_protected "$a" && { REASON="Writing to protected files with a redirect is forbidden."; return 0; }
  done < <(grep -oE '[0-9]*>[>|]?[[:space:]]*[^[:space:];|&<>]+' <<<"$1" | sed -E 's/^[0-9]*>[>|]?[[:space:]]*//' | grep -v '^&' || true)
  return 1
}

# path_args_reason <dir>: per-command path checks on the parsed ARGS.
#  - globs that can match a .env file (cat .en?, find -name '*.en[v]');
#  - paths that resolve, through symlinks made earlier, to a secret (ln -s ~/homeserver x; cat x/secrets/y);
#  - links whose target is a secret folder or a folder above one, or a folder named secrets;
#  - recursive search or listing rooted at ~/homeserver, ~ or / (find, grep -r, rg, tree, ls -R, du).
path_args_reason() {
  local dir="$1" a v recursive=0
  for a in "${ARGS[@]}"; do
    v="${a##*=}"
    if glob_may_match_env "$v"; then REASON="A glob that can match .env files is forbidden: $a"; return 0; fi
    [[ "$v" == */* || "$v" == .* || "$v" == "~"* ]] || continue
    [[ "$v" == *://* ]] && continue
    if is_sensitive_path "$(normalise_path "$v" "$dir")"; then
      REASON="Shell access to secrets, credentials, .env files or production data is forbidden (resolved: $a)."; return 0
    fi
  done
  case "$CMD" in
    ln|link|cp)
      if [ "$CMD" != cp ] || printf '%s\n' "${ARGS[@]}" | grep -qE '^-[[:alnum:]]*[sl]|^--(symbolic-)?link$'; then
        for a in "${ARGS[@]}"; do
          [[ "$a" == -* ]] && continue
          v="$(normalise_path "$a" "$dir")"
          if is_sensitive_root_or_parent "$v" || [[ "/${v#/}/" == */secrets/* ]]; then
            REASON="Linking to a secrets folder (or a folder above one) is forbidden: $a"; return 0
          fi
        done
      fi ;;
    find|rg|ag|fd|fdfind|tree|du|locate)
      recursive=1 ;;
    grep|egrep|fgrep|ls)
      printf '%s\n' "${ARGS[@]}" | grep -qE '^-[[:alnum:]]*[rR]|^--recursive|^--dereference-recursive' && recursive=1 ;;
  esac
  if [ "$recursive" -eq 1 ]; then
    for a in "${ARGS[@]}"; do
      [[ "$a" == -* ]] && continue
      [[ "$a" == */* || "$a" == "~"* || "$a" == . || "$a" == .. ]] || continue
      if is_sensitive_root_or_parent "$a" "$dir"; then
        REASON="Searching or listing a folder that contains secrets ($a) is forbidden."; return 0
      fi
    done
  fi
  return 1
}

# shell_reason <command>: checks every simple command in the line; tracks cd for git checks.
shell_reason() {
  local c="$1" seg dir="$AGENT_CWD"
  REASON=""
  redirect_reason "$c" && return 0
  while IFS= read -r seg; do
    parse_segment "$seg" || continue
    segment_reason "$c" "$dir" && return 0
    path_args_reason "$dir" && return 0
    if [[ "$CMD" == cd || "$CMD" == pushd ]]; then
      dir="$(normalise_path "${ARGS[0]:-$HOME}" "$dir")"
    fi
  done < <(sed -E 's/(\|\||&&|[;|&()]|\$\(|`)/\n/g' <<<"$c")
  return 1
}

# Nested commands: bash/sh/zsh -c '...', bash <<< '...', eval '...', and `echo ... | sh`.
read -r -d '' INNER_PL <<'PL' || true
my $q = qr/(?:'([^']*)'|"((?:[^"\\]|\\.)*)"|(\S+))/;
while (/(?:^|[\s;&|(`{!])(?:\S*\/)?(?:ba|da|z|k|a)?sh\s+(?:-[A-Za-z]+\s+)*-[A-Za-z]*c[A-Za-z]*\s+$q/g) {
  my $s = defined $1 ? $1 : defined $2 ? $2 : $3; $s =~ s/\\(.)/$1/g if defined $2; print $s, "\0";
}
while (/(?:^|[\s;&|(`{!])eval\s+(?:'([^']*)'|"((?:[^"\\]|\\.)*)"|([^;&|\n]+))/g) {
  my $s = defined $1 ? $1 : defined $2 ? $2 : $3; $s =~ s/\\(.)/$1/g if defined $2; print $s, "\0";
}
while (/(?:^|[\s;&|(`{!])(?:\S*\/)?(?:ba|da|z|k|a)?sh(?:\s+-[A-Za-z]+)*\s*<<<\s*$q/g) {
  my $s = defined $1 ? $1 : defined $2 ? $2 : $3; $s =~ s/\\(.)/$1/g if defined $2; print $s, "\0";
}
if (/\|\s*(?:sudo\s+)?(?:\S*\/)?(?:ba|da|z|k|a)?sh(?:\s+-s)?\s*(?:$|[;&|)])/m) {
  my $s = $_; $s =~ s/(^|[;&|(])\s*(?:echo|printf)(?:\s+-[neE]+)?\s+/$1 /g; $s =~ s/['"]//g; print $s, "\0";
}
PL

# git commit -m/--message "..." arguments are prose: replace each quoted message with MSG so
# no check reads it. A double-quoted message that contains $ or ` (it could run a command
# substitution) is kept and checked as before. Everything outside the message (including
# commands chained after && or ;) is unchanged.
read -r -d '' COMMIT_MSG_PL <<'PL' || true
my $w = qr/(?:[^;&|\n'"]|'[^']*'|"(?:[^"\\\$`]|\\[^\$`])*")/;
1 while s{(\bgit\s$w*?\bcommit\b$w*?\s(?:-[A-Za-z]*m\s*|--message(?:=|\s+)))('[^']*'|"(?:[^"\\\$`]|\\[^\$`])*")}{${1}MSG};
print;
PL
strip_commit_messages() {
  [[ "$1" == *commit* ]] || { printf '%s' "$1"; return; }
  perl -0777 -pe "$COMMIT_MSG_PL" <<<"$1" 2>/dev/null || printf '%s' "$1"
}

check_shell() {
  local c depth="$2" flat inner
  c="$(strip_commit_messages "$1")"
  flat="${c//[\"\'\\]/}"
  if command_touches_sensitive "$c" || command_touches_sensitive "$flat"; then
    deny "Shell access to secrets, credentials, the environment, .env files, or production data is forbidden."
  fi
  # Lint-gate and hook bypass variables.
  if grep -qE '(^|[^[:alnum:]_])(SKIP|PRE_COMMIT_ALLOW_NO_CONFIG|PRE_COMMIT_HOME|GIT_CONFIG[A-Z_]*|GIT_DIR|GIT_EXEC_PATH)=' <<<"$flat" \
    || grep -qE 'LOOPKIT_HUMAN_PUSH' <<<"$flat"; then
    deny "Setting SKIP, PRE_COMMIT_*, GIT_CONFIG_*, GIT_DIR or LOOPKIT_HUMAN_PUSH bypasses the lint gate or git hooks and is forbidden."
  fi
  # Line-level checks (they also see through quoting in refspecs such as HEAD:"main").
  if grep -qE '(^|[^[:alnum:]_-])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+push([[:space:]]|$)' <<<"$flat"; then
    if grep -qE 'push[^;|&]*([[:space:]](-[[:alnum:]]*f[[:alnum:]]*|--force[^[:space:]]*|--mirror)([[:space:]]|$|[;|&])|[[:space:]]\+[^[:space:]]+)' <<<"$flat"; then
      deny "Force-pushing is forbidden."
    fi
    if grep -qE 'push[^;|&]*([[:space:]](--delete|-d)[[:space:]][^;|&]*(main|master|staging)|[[:space:]]:(refs/heads/)?(main|master|staging))([[:space:]]|$|[;|&])' <<<"$flat"; then
      deny "Deleting main/master/staging is forbidden."
    fi
    if grep -qE 'push[^;|&]*([[:space:]]|:|refs/heads/)(main|master|staging)([[:space:]]|$|[;|&])' <<<"$flat"; then
      deny "Pushing to main/master/staging is forbidden; open a PR (feature -> staging is merged by loopkit/bot-merge.sh)."
    fi
  fi
  # Merges: only loopkit/bot-merge.sh merges (feature -> staging, squash). main is human-only.
  if grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' <<<"$flat"; then
    deny "Merging directly is forbidden: use loopkit/bot-merge.sh <PR> for feature -> staging; staging -> main is merged by the human."
  fi
  if grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+(repo[[:space:]]+(edit|delete|rename|archive)|secret[[:space:]]+(set|delete)|variable[[:space:]]+(set|delete)|ruleset[[:space:]]+(create|edit|delete))' <<<"$flat"; then
    deny "Changing GitHub repository settings, secrets or rulesets is forbidden."
  fi
  if shell_reason "$c"; then
    deny "$REASON"
  fi
  [ "$depth" -lt 3 ] || return 0
  while IFS= read -r -d '' inner; do
    [ -n "$inner" ] && [ "$inner" != "$c" ] && check_shell "$inner" $((depth + 1))
  done < <(perl -0777 -ne "$INNER_PL" <<<"$c" 2>/dev/null || true)
  return 0
}

check_shell "$CMD_LINE" 0
allow
