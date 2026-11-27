#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $HOME in payloads is intentional
# Tests for protect-config.sh. Feeds synthetic PreToolUse payloads (Claude Code
# and agy formats) and checks allow/deny. Never opens any real secret file.
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/protect-config.sh"
H="$HOME"
REPO="$H/work/claw-hello"
pass=0
fail=0

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Symlink whose target is ~/.ssh (link only; nothing is read through it).
ln -s "$H/.ssh" "$TMP/innocent-looking"

# claude <expect> <tool> <tool_input-json>
claude() {
  local expect="$1" tool="$2" input="$3" rc
  jq -n --arg t "$tool" --argjson i "$input" --arg cwd "$REPO" \
    '{tool_name: $t, tool_input: $i, cwd: $cwd}' | "$HOOK" >/dev/null 2>&1
  rc=$?
  check "$expect" "$([ "$rc" -eq 2 ] && echo deny || echo allow)" "claude $tool $input"
}

# agy <expect> <tool> <args-json>
agy() {
  local expect="$1" tool="$2" args="$3" out got
  out="$(jq -n --arg t "$tool" --argjson a "$args" --arg cwd "$REPO" \
    '{toolCall: {id: "t1", name: $t, args: $a}, cwd: $cwd}' | "$HOOK" 2>/dev/null)"
  got="$(jq -r '.decision // "allow"' <<<"$out")"
  check "$expect" "$got" "agy $tool $args"
}

check() {
  if [ "$1" = "$2" ]; then
    pass=$((pass + 1)); printf 'PASS  %-5s %s\n' "$2" "$3"
  else
    fail=$((fail + 1)); printf 'FAIL  want=%s got=%s  %s\n' "$1" "$2" "$3"
  fi
}

echo "== Claude Code: file tools =="
claude deny  Read  "{\"file_path\":\"$H/homeserver/secrets/openclaw-github.env\"}"
claude deny  Read  '{"file_path":"~/homeserver/secrets/anything"}'
claude deny  Read  '{"file_path":"~/.ssh/id_ed25519"}'
claude deny  Read  '{"file_path":"$HOME/.config/gh/hosts.yml"}'
claude deny  Read  "{\"file_path\":\"$REPO/.env\"}"
claude deny  Read  '{"file_path":"config/prod.env"}'
claude deny  Read  "{\"file_path\":\"$REPO/../../homeserver/secrets/x\"}"
claude deny  Read  "{\"file_path\":\"$TMP/innocent-looking/id_rsa\"}"
claude deny  Read  '{"file_path":"/srv/prod/claw-hello/data/app.db"}'
claude deny  Edit  '{"file_path":"/srv/prod/cook-book/data/x.json","old_string":"a","new_string":"b"}'
claude deny  Write '{"file_path":"/srv/prod/calling-card/data/new","content":"x"}'
claude deny  Read  '{"file_path":"/srv/apps/claw-hello/data/app.db"}'
claude deny  Read  '{"file_path":"/srv/apps/../prod/claw-hello/data/app.db"}'
claude deny  Write "{\"file_path\":\"$REPO/.env\",\"content\":\"X=1\"}"
claude deny  Glob  '{"pattern":"**/*.env"}'
claude deny  Glob  '{"pattern":"*","path":"/srv/apps"}'
claude deny  Glob  '{"pattern":"**/*.db","path":"/srv"}'
claude deny  Glob  '{"pattern":"/srv/prod/**"}'
claude deny  Grep  '{"pattern":"TOKEN","path":"~/.ssh"}'
claude deny  Grep  '{"pattern":"x","path":"/srv/prod/claw-hello"}'
claude allow Read  "{\"file_path\":\"$REPO/app.py\"}"
claude allow Read  "{\"file_path\":\"$REPO/.env.example\"}"
claude allow Edit  '{"file_path":"/srv/apps/claw-hello-staging/data/x.json","old_string":"a","new_string":"b"}'
claude allow Grep  "{\"pattern\":\"\\\\.env\",\"path\":\"$REPO\"}"
claude allow Write "{\"file_path\":\"$REPO/notes.md\",\"content\":\"never read ~/.ssh or .env\"}"

echo "== Claude Code: Bash =="
claude deny  Bash '{"command":"cat ~/homeserver/secrets/openclaw-github.env"}'
claude deny  Bash '{"command":"cd ~/homeserver && ls secrets/"}'
claude deny  Bash '{"command":"ls -la ~/.ssh"}'
claude deny  Bash '{"command":"cat $HOME/.config/gh/hosts.yml"}'
claude deny  Bash '{"command":"cat .env"}'
claude deny  Bash '{"command":"set -a; source app.env; set +a"}'
claude deny  Bash '{"command":"ls /srv/prod/claw-hello/data"}'
claude deny  Bash '{"command":"du -sh /srv/prod/*"}'
claude deny  Bash '{"command":"cp x /srv/prod/cook-book/data/"}'
claude deny  Bash '{"command":"find /srv -name \"*.db\""}'
claude deny  Bash '{"command":"ls /srv/apps/claw-hello/data"}'
claude deny  Bash '{"command":"find /srv/apps -name \"*.db\""}'
claude deny  Bash '{"command":"gh auth token"}'
claude deny  Bash '{"command":"GH_TOKEN=$(gh auth token) gh pr list"}'
claude deny  Bash '{"command":"printenv"}'
claude deny  Bash '{"command":"printenv GH_BOT_TOKEN"}'
claude deny  Bash '{"command":"env"}'
claude deny  Bash '{"command":"env | grep -i token"}'
claude deny  Bash '{"command":"cd app && env"}'
claude deny  Bash '{"command":"X=$(printenv HOME); echo $X"}'
claude deny  Bash '{"command":"/usr/bin/env"}'
claude allow Bash '{"command":"ls /srv/apps/claw-hello-staging/data"}'
claude allow Bash '{"command":"python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"}'
claude allow Bash '{"command":"git status && make test"}'
claude allow Bash '{"command":"gh auth status && gh pr list"}'
claude allow Bash '{"command":"cat docs/environment.md && grep -rn environ src/"}'
claude allow Bash '{"command":"echo $VIRTUAL_ENV"}'
claude allow Bash '{"command":"cat > run.sh <<X\n#!/usr/bin/env bash\nX"}'
claude allow Bash '{"command":"ls /srv/apps/claw-hello-staging/data && du -sh /srv/apps/claw-hello-staging"}'

echo "== Claude Code: existing rules still hold =="
claude deny  Edit '{"file_path":".github/workflows/ci.yml","old_string":"a","new_string":"b"}'
claude deny  Bash '{"command":"git push origin main"}'

echo "== agy =="
agy deny  view_file   "{\"AbsolutePath\":\"$H/.ssh/id_rsa\"}"
agy deny  list_dir    "{\"DirectoryPath\":\"$H/homeserver/secrets\"}"
agy deny  grep_search "{\"SearchPath\":\"$H/.config/gh\",\"Query\":\"oauth\"}"
agy deny  view_file   "{\"AbsolutePath\":\"$REPO/.env\"}"
agy deny  run_command '{"CommandLine":"cat /srv/prod/cook-book/data/a.json"}'
agy deny  run_command '{"CommandLine":"printenv"}'
agy deny  list_dir    '{"DirectoryPath":"/srv/prod"}'
agy deny  run_command '{"CommandLine":"cat ~/homeserver/secrets/x.env"}'
agy deny  write_to_file '{"TargetFile":"/srv/prod/claw-hello/data/x","CodeContent":"y"}'
agy allow view_file   "{\"AbsolutePath\":\"$REPO/README.md\"}"
agy allow write_to_file '{"TargetFile":"/srv/apps/claw-hello-staging/data/x","CodeContent":"see ~/.ssh and .env"}'
agy allow run_command '{"CommandLine":"make test"}'

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
