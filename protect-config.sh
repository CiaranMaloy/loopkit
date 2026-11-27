#!/usr/bin/env bash
# PreToolUse safety hook for the improvement loop. Supports BOTH:
#   - Antigravity camelCase PreToolUse JSON (toolCall.name / toolCall.args -> stdout JSON decision)
#   - Claude Code snake_case PreToolUse JSON (tool_name / tool_input -> stderr + exit 2)
#
# Blocks:
#   1. ANY access (read/list/search/edit/write/shell) to ~/homeserver/secrets/, ~/.ssh/,
#      ~/.config/gh/, any *.env file, production data in /srv/prod/ (and /srv itself),
#      and any /srv/apps/<name> folder whose name does not end in -staging.
#   2. Editing (any non-read tool, or a mutating shell command) of .github/, lint/type/security
#      configs, the [tool.*] lint sections of pyproject.toml, hook configs, the loopkit
#      toolkit ($HOME/work/loopkit/), and the improvement-loop skill.
#   3. Shell commands that touch production infrastructure: tailscale serve/funnel/up/down/set,
#      any incus command, state-changing systemctl/service, docker compose on any project not
#      named *-staging/*-preview (no -p = folder name = production), docker stop/rm/... on
#      non-staging/preview containers, gh workflow run/enable/disable, runner API writes,
#      ssh/scp/rsync to the agents VM. These are human:decision items.
#   4. Shell commands that: push to main/master, force-push, delete main/master/staging,
#      mutate GitHub rulesets / branch protection / repo settings, print credentials or the
#      environment (gh auth token, printenv, env), or reference the bot token variables
#      (use loopkit/bot-merge.sh instead).
# Shell checks are best-effort pattern matches; GitHub rulesets are the server-side backstop.
set -euo pipefail

PAYLOAD="$(cat)"

if [ -z "$PAYLOAD" ]; then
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

AGENT_CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
[ -n "$AGENT_CWD" ] || AGENT_CWD="$PWD"

# Expand ~ / $HOME, resolve relative paths against the agent's cwd, normalise ../ and
# follow symlinks (realpath -m never reads file contents).
normalise_path() {
  local p="$1"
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
  realpath -m -- "$p" 2>/dev/null || printf '%s' "$p"
}

# --- 1. Sensitive paths ------------------------------------------------------
is_sensitive_path() {
  local p
  [ -n "$1" ] || return 1
  p="$(normalise_path "$1")"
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
  # Bot token variables: only loopkit/bot-merge.sh may use them.
  grep -qE '(GH_BOT_TOKEN|GITHUB_BOT_TOKEN)' <<<"$c" && return 0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    top="${m#/srv/apps}"
    top="${top#/}"
    [[ -n "$top" && "$top" == *-staging ]] || return 0
  done < <(grep -oE '/srv/apps(/[^/[:space:]"'\'';|&)<>]*)?' <<<"$c" || true)
  return 1
}

# Path-like arguments only (never file contents, so docs/compose files that merely
# mention these paths can still be read and edited).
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
  deny "Shell access to secrets, credentials, the environment, *.env files, or production data is forbidden."
fi

# --- 2. Protected config / toolkit --------------------------------------------
is_protected_path() {
  local raw="${1#./}" p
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
      ruff.toml|*/ruff.toml|.ruff.toml|*/.ruff.toml) return 0 ;;
      mypy.ini|*/mypy.ini|.mypy.ini|*/.mypy.ini) return 0 ;;
      .bandit|*/.bandit|.bandit.yaml|*/.bandit.yaml|.bandit.yml|*/.bandit.yml) return 0 ;;
      .gitleaks.toml|*/.gitleaks.toml) return 0 ;;
      .hadolint.yaml|*/.hadolint.yaml|.hadolint.yml|*/.hadolint.yml) return 0 ;;
      .pylintrc|*/.pylintrc|.jscpd.json|*/.jscpd.json|.semgrep.yml|*/.semgrep.yml|.semgrep.yaml|*/.semgrep.yaml) return 0 ;;
      loopkit/*|*/loopkit/protect-config.sh) return 0 ;;
    esac
  done
  return 1
}

# Tools that only read. Every other tool (including unknown agy tools) is treated as
# a possible write and checked against the protected paths.
is_read_only_tool() {
  case "$1" in
    Read|Glob|Grep|LS|WebFetch|WebSearch|TodoWrite|Task|Agent|ToolSearch) return 0 ;;
    view_file|view_file_outline|view_code_item|list_dir|grep_search|find_by_name|codebase_search|read_url_content|search_web) return 0 ;;
    run_command|Bash) return 0 ;;  # shell is checked separately below
  esac
  return 1
}

if ! is_read_only_tool "$TOOL_NAME"; then
  while IFS= read -r arg; do
    [ -n "$arg" ] || continue
    if is_protected_path "$arg"; then
      deny "Editing protected CI, lint/type-check, hook config, loopkit or the improvement-loop skill is forbidden: $arg"
    fi
    if [[ "$arg" == "pyproject.toml" || "$arg" == */pyproject.toml ]] \
      && grep -qE '\[tool\.(ruff|mypy|bandit|pylint|pytest)' <<<"$EDIT_TEXT"; then
      deny "Modifying linter/type-checker sections inside pyproject.toml is forbidden: $arg"
    fi
  done <<<"$PATH_ARGS"
fi

PROT_RE='(^|/)\.github(/|$)|ruff\.toml$|mypy\.ini$|(^|/)\.bandit|\.gitleaks\.toml$|\.hadolint\.ya?ml$|\.pylintrc$|\.jscpd\.json$|\.semgrep\.ya?ml$|\.agents/hooks\.json$|\.claude/settings(\.local)?\.json$|(^|/)loopkit(/|$)|skills/improvement-loop(/|$)'

arg_is_protected() {
  local a="$1"
  a="${a#[\"\']}"
  a="${a%[\"\']}"
  [ -n "$a" ] || return 1
  grep -qE "$PROT_RE" <<<"$a" && return 0
  is_protected_path "$a"
}

shell_mutates_protected() {
  local c="$1" seg cmd i last a
  local -a w args
  # Redirect targets: > file, >> file
  while IFS= read -r a; do
    [ -n "$a" ] && arg_is_protected "$a" && return 0
  done < <(grep -oE '[0-9]*>>?[[:space:]]*[^[:space:];|&<>]+' <<<"$c" | sed -E 's/^[0-9]*>>?[[:space:]]*//' | grep -v '^&' || true)
  while IFS= read -r seg; do
    set -f
    read -r -a w <<<"$seg" || true
    set +f
    i=0
    while [ "$i" -lt "${#w[@]}" ] && { [[ "${w[$i]}" == *=* && "${w[$i]}" != -* ]] || [ "${w[$i]}" = sudo ]; }; do
      i=$((i + 1))
    done
    [ "$i" -lt "${#w[@]}" ] || continue
    cmd="${w[$i]##*/}"
    args=("${w[@]:$((i + 1))}")
    [ "${#args[@]}" -gt 0 ] || continue
    case "$cmd" in
      rm|rmdir|unlink|shred|chmod|chown|truncate|touch|tee|mv)
        for a in "${args[@]}"; do [[ "$a" == -* ]] || ! arg_is_protected "$a" || return 0; done ;;
      cp|install|ln|rsync)
        last="${args[$((${#args[@]} - 1))]}"
        arg_is_protected "$last" && return 0 ;;
      sed|perl)
        if printf '%s\n' "${args[@]}" | grep -qE '^(-[[:alnum:]]*i|--in-place)'; then
          for a in "${args[@]}"; do [[ "$a" == -* ]] || ! arg_is_protected "$a" || return 0; done
        fi ;;
      dd)
        for a in "${args[@]}"; do [[ "$a" != of=* ]] || ! arg_is_protected "${a#of=}" || return 0; done ;;
      python|python3|node|ruby)
        if printf '%s\n' "${args[@]}" | grep -qxE -- '-c|-e'; then
          grep -qE "$PROT_RE" <<<"$seg" && return 0
          grep -qE '(work/loopkit|\.github/|hooks\.json|settings(\.local)?\.json)' <<<"$seg" && return 0
        fi ;;
      git)
        if printf '%s\n' "${args[@]}" | grep -qxE 'checkout|restore|rm|mv|apply'; then
          for a in "${args[@]}"; do [[ "$a" == -* ]] || ! arg_is_protected "$a" || return 0; done
        fi ;;
    esac
  done < <(sed -E 's/(\|\||&&|[;|&]|\$\(|`)/\n/g' <<<"$c")
  return 1
}

# Production infrastructure: existing deployments, runners and tailscale routes are never
# changed by agents. Only *-staging / *-preview compose projects may be managed.
is_loop_env_name() {
  local n="${1//\"/}"
  n="${n//\'/}"
  [[ "$n" == *-staging || "$n" == *-preview || "$n" == *-staging-* || "$n" == *-preview-* ]]
}

prod_infra_reason() {
  local c="$1" seg cmd i a sub proj
  local -a w args
  while IFS= read -r seg; do
    set -f
    read -r -a w <<<"$seg" || true
    set +f
    i=0
    proj=""
    while [ "$i" -lt "${#w[@]}" ] && { [[ "${w[$i]}" == *=* && "${w[$i]}" != -* ]] || [ "${w[$i]}" = sudo ]; }; do
      [[ "${w[$i]}" == COMPOSE_PROJECT_NAME=* ]] && proj="${w[$i]#COMPOSE_PROJECT_NAME=}"
      i=$((i + 1))
    done
    [ "$i" -lt "${#w[@]}" ] || continue
    cmd="${w[$i]##*/}"
    args=("${w[@]:$((i + 1))}")
    case "$cmd" in
      incus|lxc)
        echo "incus"; return 0 ;;
      tailscale)
        case "${args[0]:-}" in
          serve|funnel) [ "${args[1]:-}" = status ] || { echo "tailscale ${args[0]}"; return 0; } ;;
          up|down|set|logout|cert) echo "tailscale ${args[0]}"; return 0 ;;
        esac ;;
      systemctl|service)
        sub=""
        for a in "${args[@]}"; do [[ "$a" == -* ]] && continue; sub="$a"; break; done
        [ "$cmd" = service ] && sub="${args[1]:-}"
        case "$sub" in
          ''|status|is-active|is-enabled|is-failed|list-units|list-unit-files|list-timers|list-sockets|show|cat|help) ;;
          *) echo "$cmd $sub"; return 0 ;;
        esac ;;
      docker|docker-compose)
        local -a rest=("${args[@]}")
        if [ "$cmd" = docker ]; then
          if [ "${rest[0]:-}" = compose ]; then
            rest=("${rest[@]:1}")
          else
            case "${rest[0]:-}" in
              stop|kill|rm|restart|update|rename|pause|unpause|start)
                for a in "${rest[@]:1}"; do
                  [[ "$a" == -* ]] && continue
                  is_loop_env_name "$a" || { echo "docker ${rest[0]} $a"; return 0; }
                done ;;
            esac
            continue
          fi
        fi
        sub=""
        local skip=0
        for a in "${rest[@]}"; do
          if [ "$skip" = proj ]; then proj="$a"; skip=0; continue; fi
          if [ "$skip" = 1 ]; then skip=0; continue; fi
          case "$a" in
            -p|--project-name) skip=proj ;;
            --project-name=*) proj="${a#--project-name=}" ;;
            -f|--file|--project-directory|--env-file|--profile|--ansi|--progress|--parallel) skip=1 ;;
            -*) ;;
            *) sub="$a"; break ;;
          esac
        done
        case "$sub" in
          ''|ps|ls|logs|config|images|top|version|port|events) ;;
          *) if [ -z "$proj" ] || ! is_loop_env_name "$proj"; then
               echo "docker compose $sub on project '${proj:-<folder name>}'"; return 0
             fi ;;
        esac ;;
      ssh|scp|rsync)
        for a in "${args[@]}"; do
          [[ "$a" == *10.77.0.10* || "$a" == agents || "$a" == *@agents || "$a" == agents:* ]] && { echo "$cmd to the agents VM"; return 0; }
        done ;;
      gh)
        if [ "${args[0]:-}" = workflow ] && [[ "${args[1]:-}" =~ ^(run|enable|disable)$ ]]; then
          echo "gh workflow ${args[1]}"; return 0
        fi
        if [ "${args[0]:-}" = api ] && printf '%s\n' "${args[@]}" | grep -qE 'actions/(runners|workflows)' \
          && printf '%s\n' "${args[@]}" | grep -qxE -- '-X|--method|-f|-F|--field|--raw-field|--input'; then
          echo "gh api write to Actions runners/workflows"; return 0
        fi ;;
    esac
  done < <(sed -E 's/(\|\||&&|[;|&]|\$\(|`)/\n/g' <<<"$c")
  return 1
}

# --- 3. Shell commands ---------------------------------------------------------
if [ -n "$CMD_LINE" ]; then
  C="$CMD_LINE"
  if grep -qE '(^|[^[:alnum:]_-])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+push([[:space:]]|$)' <<<"$C"; then
    # Force pushes: -f / --force / --force-with-lease / --force-if-includes / --mirror / +refspec
    if grep -qE 'push[^;|&]*([[:space:]](-[[:alnum:]]*f[[:alnum:]]*|--force[^[:space:]]*|--mirror)([[:space:]]|$|[;|&])|[[:space:]]\+[^[:space:]]+)' <<<"$C"; then
      deny "Force-pushing is forbidden."
    fi
    # Pushes whose destination is main/master/staging (main, HEAD:staging, x:refs/heads/main, ...)
    if grep -qE 'push[^;|&]*([[:space:]]|:|refs/heads/)(main|master|staging)([[:space:]]|$|[;|&])' <<<"$C"; then
      deny "Pushing to main/master/staging is forbidden; open a PR (feature -> staging is merged by loopkit/bot-merge.sh)."
    fi
    # Deleting protected branches: --delete / -d <branch>, or :branch
    if grep -qE 'push[^;|&]*([[:space:]](--delete|-d)[[:space:]][^;|&]*(main|master|staging)|[[:space:]]:(refs/heads/)?(main|master|staging))([[:space:]]|$|[;|&])' <<<"$C"; then
      deny "Deleting main/master/staging is forbidden."
    fi
    # Bare 'git push' while the agent's checkout is on main/master
    BRANCH="$(git -C "$AGENT_CWD" symbolic-ref --short HEAD 2>/dev/null || true)"
    if [[ "$BRANCH" == "main" || "$BRANCH" == "master" || "$BRANCH" == "staging" ]] \
      && grep -qE 'push([[:space:]]+(-u|--set-upstream|origin))*[[:space:]]*($|[;|&])' <<<"$C"; then
      deny "Pushing while on $BRANCH is forbidden; create a branch and open a PR."
    fi
  fi
  # Merges: only loopkit/bot-merge.sh merges (feature -> staging, squash). main is human-only.
  if grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' <<<"$C"; then
    deny "Merging directly is forbidden: use loopkit/bot-merge.sh <PR> for feature -> staging; staging -> main is merged by the human."
  fi
  # GitHub rulesets, branch protection and repo settings
  if grep -qiE 'gh[[:space:]]+api[^;|&]*(rulesets|/protection|/branches/[^[:space:]]+/rename)' <<<"$C" \
    && grep -qiE '(-X|--method)[[:space:]]*(PUT|POST|PATCH|DELETE)|[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]]' <<<"$C"; then
    deny "Modifying GitHub rulesets or branch protection is forbidden."
  fi
  if grep -qiE 'gh[[:space:]]+api[^;|&]*repos/[^/[:space:]]+/[^/[:space:]]+([[:space:]]|$)' <<<"$C" \
    && grep -qiE '(-X|--method)[[:space:]]*(PATCH|PUT|DELETE)' <<<"$C"; then
    deny "Changing or deleting GitHub repository settings is forbidden."
  fi
  if grep -qE '(^|[^[:alnum:]_-])gh[[:space:]]+(repo[[:space:]]+(edit|delete|rename|archive)|secret[[:space:]]+(set|delete)|variable[[:space:]]+(set|delete)|ruleset[[:space:]]+(create|edit|delete))' <<<"$C"; then
    deny "Changing GitHub repository settings, secrets or rulesets is forbidden."
  fi
  # Production infrastructure (deployments, runners, tailscale routes, the agents VM)
  if PROD_REASON="$(prod_infra_reason "$C")"; then
    deny "'$PROD_REASON' can affect production and needs the human: open a needs-human + human:decision issue instead."
  fi
  # Shell commands that WRITE to protected config, loopkit or the skill (reading and
  # running loopkit scripts, or copying templates out of loopkit, stays allowed).
  if shell_mutates_protected "$C"; then
    deny "Mutating protected CI, lint/type-check, hook config, loopkit or the improvement-loop skill via shell is forbidden."
  fi
fi

allow
