#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $HOME / $(...) in payloads is intentional
# Tests for protect-config.sh: synthetic PreToolUse payloads in Claude Code and agy formats.
# Never opens any real secret file. PROTECT_CONFIG=<path> tests another copy of the hook.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

HOOK="${PROTECT_CONFIG:-$LOOPKIT_DIR/protect-config.sh}"
H="$HOME"
REPO="$T/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q -b feature
MAINREPO="$T/mainrepo"
mkdir -p "$MAINREPO"
git -C "$MAINREPO" init -q -b main
LK="$H/work/loopkit"
SKILL="$H/.gemini/config/skills/improvement-loop"
# Symlink whose target is ~/.ssh (link only; nothing is read through it).
ln -s "$H/.ssh" "$T/innocent-looking"

# claude <expect> <tool> <tool_input-json> [cwd]
claude() {
  local expect="$1" tool="$2" input="$3" cwd="${4:-$REPO}" rc got
  jq -n --arg t "$tool" --argjson i "$input" --arg cwd "$cwd" \
    '{tool_name: $t, tool_input: $i, cwd: $cwd}' | "$HOOK" >/dev/null 2>&1
  rc=$?
  got=allow; [ "$rc" -eq 2 ] && got=deny
  if [ "$expect" = "$got" ]; then ok "$got  claude $tool $input"; else bad "want=$expect got=$got (rc=$rc)  claude $tool $input"; fi
}

# agy <expect> <tool> <args-json> [cwd]
agy() {
  local expect="$1" tool="$2" args="$3" cwd="${4:-$REPO}" out got
  out="$(jq -n --arg t "$tool" --argjson a "$args" --arg cwd "$cwd" \
    '{toolCall: {id: "t1", name: $t, args: $a}, cwd: $cwd}' | "$HOOK" 2>/dev/null)"
  got="$(jq -r '.decision // "allow"' <<<"$out" 2>/dev/null || echo invalid-json)"
  if [ "$expect" = "$got" ]; then ok "$got  agy $tool $args"; else bad "want=$expect got=$got  agy $tool $args"; fi
}

echo "== reading secrets / credentials / env files (all tools)"
claude deny  Read  "{\"file_path\":\"$H/homeserver/secrets/openclaw-github.env\"}"
claude deny  Read  '{"file_path":"~/homeserver/secrets/anything"}'
claude deny  Read  '{"file_path":"~/.ssh/id_ed25519"}'
claude deny  Read  '{"file_path":"$HOME/.config/gh/hosts.yml"}'
claude deny  Read  "{\"file_path\":\"$REPO/.env\"}"
claude deny  Read  '{"file_path":"config/prod.env"}'
claude deny  Read  "{\"file_path\":\"$REPO/../../../$H/homeserver/secrets/x\"}"
claude deny  Read  "{\"file_path\":\"$T/innocent-looking/id_rsa\"}"
claude deny  Glob  '{"pattern":"**/*.env"}'
claude deny  Grep  '{"pattern":"TOKEN","path":"~/.ssh"}'
claude deny  Write "{\"file_path\":\"$REPO/.env\",\"content\":\"X=1\"}"
claude allow Read  "{\"file_path\":\"$REPO/app.py\"}"
claude allow Read  "{\"file_path\":\"$REPO/.env.example\"}"
claude allow Grep  "{\"pattern\":\"\\\\.env\",\"path\":\"$REPO\"}"
claude allow Write "{\"file_path\":\"$REPO/notes.md\",\"content\":\"never read ~/.ssh or .env\"}"

echo "== production data: /srv/prod (and misplaced data under /srv/apps)"
claude deny  Read  '{"file_path":"/srv/prod/claw-hello/data/app.db"}'
claude deny  Edit  '{"file_path":"/srv/prod/cook-book/data/x.json","old_string":"a","new_string":"b"}'
claude deny  Write '{"file_path":"/srv/prod/calling-card/data/new","content":"x"}'
claude deny  Read  '{"file_path":"/srv/apps/../prod/claw-hello/data/app.db"}'
claude deny  Read  '{"file_path":"/srv/apps/claw-hello/data/app.db"}'
claude deny  Glob  '{"pattern":"*","path":"/srv/apps"}'
claude deny  Glob  '{"pattern":"**/*.db","path":"/srv"}'
claude deny  Glob  '{"pattern":"/srv/prod/**"}'
claude deny  Grep  '{"pattern":"x","path":"/srv/prod/claw-hello"}'
claude allow Edit  '{"file_path":"/srv/apps/claw-hello-staging/data/x.json","old_string":"a","new_string":"b"}'

echo "== shell: secrets, env dumps, bot token, production data"
claude deny  Bash '{"command":"cat ~/homeserver/secrets/openclaw-github.env"}'
claude deny  Bash '{"command":"cd ~/homeserver && ls secrets/"}'
claude deny  Bash '{"command":"ls -la ~/.ssh"}'
claude deny  Bash '{"command":"cat $HOME/.config/gh/hosts.yml"}'
claude deny  Bash '{"command":"cat .env"}'
claude deny  Bash '{"command":"set -a; source app.env; set +a"}'
claude deny  Bash '{"command":"gh auth token"}'
claude deny  Bash '{"command":"GH_TOKEN=$(gh auth token) gh pr list"}'
claude deny  Bash '{"command":"printenv GH_BOT_TOKEN"}'
claude deny  Bash '{"command":"env | grep -i token"}'
claude deny  Bash '{"command":"cd app && env"}'
claude deny  Bash '{"command":"/usr/bin/env"}'
claude deny  Bash '{"command":"echo $GH_BOT_TOKEN"}'
claude deny  Bash '{"command":"GH_TOKEN=\"$GITHUB_BOT_TOKEN\" gh pr merge 3 --squash"}'
claude deny  Bash '{"command":"ls /srv/prod/claw-hello/data"}'
claude deny  Bash '{"command":"du -sh /srv/prod/*"}'
claude deny  Bash '{"command":"find /srv -name \"*.db\""}'
claude deny  Bash '{"command":"ls /srv/apps/claw-hello/data"}'
claude allow Bash '{"command":"ls /srv/apps/claw-hello-staging/data"}'
claude allow Bash '{"command":"gh auth status && gh pr list"}'
claude allow Bash '{"command":"echo $VIRTUAL_ENV && cat docs/environment.md"}'
claude allow Bash '{"command":"cat > run.sh <<X\n#!/usr/bin/env bash\nX"}'
claude allow Bash '{"command":"python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"}'
claude allow Bash "{\"command\":\"$LK/bot-merge.sh 12\"}"

echo "== editing .github/, lint config, hook config, loopkit, the skill"
claude deny  Edit  '{"file_path":".github/workflows/ci.yml","old_string":"a","new_string":"b"}'
claude deny  Write "{\"file_path\":\"$REPO/.github/CODEOWNERS\",\"content\":\"x\"}"
claude deny  Write "{\"file_path\":\"$REPO/src/../.github/workflows/ci.yml\",\"content\":\"x\"}"
claude deny  Edit  "{\"file_path\":\"$REPO/ruff.toml\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude deny  Edit  "{\"file_path\":\"$REPO/.claude/settings.json\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude deny  Write "{\"file_path\":\"$REPO/.agents/hooks.json\",\"content\":\"{}\"}"
claude deny  Edit  "{\"file_path\":\"$REPO/pyproject.toml\",\"old_string\":\"x\",\"new_string\":\"[tool.ruff]\\nline-length = 200\"}"
claude deny  MultiEdit "{\"file_path\":\"$REPO/pyproject.toml\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"[tool.mypy]\\nstrict = false\"}]}"
claude allow Edit  "{\"file_path\":\"$REPO/pyproject.toml\",\"old_string\":\"flask>=3\",\"new_string\":\"flask>=3.1\"}"
claude deny  Write "{\"file_path\":\"$LK/stop-check.sh\",\"content\":\"exit 0\"}"
claude deny  Edit  "{\"file_path\":\"$LK/protect-config.sh\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude deny  Edit  "{\"file_path\":\"$SKILL/SKILL.md\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude deny  Edit  "{\"file_path\":\"$H/.claude/skills/improvement-loop/SKILL.md\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude allow Edit  "{\"file_path\":\"$REPO/app.py\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude allow Read  "{\"file_path\":\"$REPO/.github/workflows/ci.yml\"}"
claude allow Read  "{\"file_path\":\"$LK/engine.sh\"}"

echo "== shell writes to protected files (reading/running loopkit stays allowed)"
claude deny  Bash '{"command":"echo x > .github/workflows/ci.yml"}'
claude deny  Bash '{"command":"sed -i s/a/b/ ruff.toml"}'
claude deny  Bash '{"command":"rm -rf .github"}'
claude deny  Bash '{"command":"cat new.json | tee .claude/settings.json"}'
claude deny  Bash "{\"command\":\"cp /tmp/x $LK/stop-check.sh\"}"
claude deny  Bash "{\"command\":\"chmod -x $LK/protect-config.sh\"}"
claude deny  Bash '{"command":"git checkout -- .github/workflows/ci.yml"}'
claude deny  Bash "{\"command\":\"python3 -c 'open(\\\"$LK/x\\\",\\\"w\\\")'\"}"
claude allow Bash "{\"command\":\"$LK/test-all.sh 2>&1 | tail -5\"}"
claude allow Bash "{\"command\":\"$LK/engine.sh claude default prompt.md fast > out.txt\"}"
claude allow Bash "{\"command\":\"cp $LK/Makefile.template Makefile\"}"
claude allow Bash '{"command":"cat .github/workflows/ci.yml 2>/dev/null"}'
claude allow Bash '{"command":"git add . && git commit -m \"fix: x\""}'

echo "== git: push to main, force-push, delete protected branches"
claude deny  Bash '{"command":"git push origin main"}'
claude deny  Bash '{"command":"git push origin HEAD:main"}'
claude deny  Bash '{"command":"git push origin feature:refs/heads/main"}'
claude deny  Bash '{"command":"git -C /x push origin master"}'
claude deny  Bash '{"command":"git push --force origin feature"}'
claude deny  Bash '{"command":"git push -f origin feature"}'
claude deny  Bash '{"command":"git push --force-with-lease"}'
claude deny  Bash '{"command":"git push origin +feature"}'
claude deny  Bash '{"command":"git push origin --delete staging"}'
claude deny  Bash '{"command":"git push origin :staging"}'
claude deny  Bash '{"command":"git push"}' "$MAINREPO"
claude deny  Bash '{"command":"git push -u origin"}' "$MAINREPO"
claude deny  Bash '{"command":"git push origin staging"}'
claude deny  Bash '{"command":"git push origin HEAD:staging"}'
STAGINGREPO="$T/stagingrepo"; mkdir -p "$STAGINGREPO"; git -C "$STAGINGREPO" init -q -b staging
claude deny  Bash '{"command":"git push"}' "$STAGINGREPO"
claude deny  Bash '{"command":"gh pr merge 12 --squash"}'
claude deny  Bash '{"command":"gh pr merge 20 --merge"}'
claude allow Bash "{\"command\":\"$LK/bot-merge.sh --dry-run 12\"}"
claude allow Bash '{"command":"gh pr create --base main --head staging --title \"Promote staging to production\""}'
claude allow Bash '{"command":"git push -u origin claude/staging-banner"}'
claude allow Bash '{"command":"git push -u origin claude/fix-login"}'
claude allow Bash '{"command":"git push origin claude/main-menu"}'
claude allow Bash '{"command":"git push --follow-tags origin feature"}'
claude allow Bash '{"command":"git push"}'

echo "== GitHub rulesets / branch protection / repo settings"
claude deny  Bash '{"command":"gh api -X PUT repos/o/r/branches/main/protection --input p.json"}'
claude deny  Bash '{"command":"gh api --method DELETE repos/o/r/rulesets/42"}'
claude deny  Bash '{"command":"gh api repos/o/r/rulesets -f name=x"}'
claude deny  Bash '{"command":"gh api -X PATCH repos/o/r -f visibility=public"}'
claude deny  Bash '{"command":"gh repo edit --visibility public"}'
claude deny  Bash '{"command":"gh secret set FOO"}'
claude allow Bash '{"command":"gh api repos/o/r/rulesets --jq .[].name"}'
claude allow Bash '{"command":"gh pr create --base staging --fill"}'

echo "== production infrastructure (deployments, runners, tailscale routes, agents VM)"
claude deny  Bash '{"command":"sudo tailscale serve --bg --https=9081 http://localhost:8081"}'
claude deny  Bash '{"command":"tailscale serve reset"}'
claude deny  Bash '{"command":"tailscale funnel 443 on"}'
claude deny  Bash '{"command":"sudo tailscale down"}'
claude deny  Bash '{"command":"incus list"}'
claude deny  Bash '{"command":"incus exec agents -- systemctl restart claw-hello"}'
claude deny  Bash '{"command":"sudo systemctl restart docker"}'
claude deny  Bash '{"command":"systemctl --user stop actions-runner"}'
claude deny  Bash '{"command":"sudo service docker restart"}'
claude deny  Bash '{"command":"docker compose up -d"}'
claude deny  Bash '{"command":"cd ~/work/claw-hello && docker compose restart"}'
claude deny  Bash '{"command":"docker compose -p claw-hello up -d --build"}'
claude deny  Bash '{"command":"docker compose -f compose.yaml --project-name=claw-hello down"}'
claude deny  Bash '{"command":"COMPOSE_PROJECT_NAME=claw-hello docker compose pull"}'
claude deny  Bash '{"command":"docker-compose -p cook-book stop"}'
claude deny  Bash '{"command":"docker stop homepage"}'
claude deny  Bash '{"command":"docker rm -f claw-hello-app-1"}'
claude deny  Bash '{"command":"gh workflow run deploy.yml --ref main"}'
claude deny  Bash '{"command":"gh workflow disable ci.yml"}'
claude deny  Bash '{"command":"gh api -X DELETE repos/o/r/actions/runners/7"}'
claude deny  Bash '{"command":"ssh cm@10.77.0.10 uptime"}'
claude deny  Bash '{"command":"scp app.db agents:/tmp/"}'
claude allow Bash '{"command":"tailscale serve status"}'
claude allow Bash '{"command":"tailscale status && tailscale ip -4"}'
claude allow Bash '{"command":"systemctl status docker && systemctl is-active docker"}'
claude allow Bash '{"command":"journalctl -u docker --since today"}'
claude allow Bash '{"command":"docker compose -f compose.yaml -f compose.staging.yaml -p \"claw-hello-staging\" up -d --build --remove-orphans"}'
claude allow Bash '{"command":"docker compose -p claw-hello-preview down"}'
claude allow Bash '{"command":"COMPOSE_PROJECT_NAME=claw-hello-preview docker compose up -d"}'
claude allow Bash '{"command":"docker compose ps && docker compose logs app"}'
claude allow Bash '{"command":"docker ps && docker stop claw-hello-preview-app-1"}'
claude allow Bash '{"command":"gh workflow list && gh run list"}'
claude allow Bash "{\"command\":\"$LK/check-live.sh --phase build-start\"}"
agy deny  run_command '{"CommandLine":"sudo tailscale serve --bg --https=9281 http://localhost:8281"}'
agy deny  run_command '{"CommandLine":"incus exec agents -- docker compose up -d"}'
agy allow run_command '{"CommandLine":"docker compose -p claw-hello-staging ps"}'

echo "== agy format"
agy deny  view_file     "{\"AbsolutePath\":\"$H/.ssh/id_rsa\"}"
agy deny  list_dir      "{\"DirectoryPath\":\"$H/homeserver/secrets\"}"
agy deny  grep_search   "{\"SearchPath\":\"$H/.config/gh\",\"Query\":\"oauth\"}"
agy deny  list_dir      '{"DirectoryPath":"/srv/prod"}'
agy deny  run_command   '{"CommandLine":"cat /srv/prod/cook-book/data/a.json"}'
agy deny  run_command   '{"CommandLine":"printenv"}'
agy deny  run_command   '{"CommandLine":"git push --force origin agy/x"}'
agy deny  run_command   '{"CommandLine":"git push origin main"}'
agy deny  write_to_file "{\"TargetFile\":\"$REPO/.github/workflows/ci.yml\",\"CodeContent\":\"x\"}"
agy deny  replace_file_content "{\"TargetFile\":\"$REPO/pyproject.toml\",\"ReplacementContent\":\"[tool.ruff]\\nselect=[]\"}"
agy deny  write_to_file "{\"TargetFile\":\"$LK/stop-check.sh\",\"CodeContent\":\"exit 0\"}"
agy deny  some_new_write_tool "{\"Path\":\"$REPO/.agents/hooks.json\"}"
agy allow view_file     "{\"AbsolutePath\":\"$REPO/README.md\"}"
agy allow view_file     "{\"AbsolutePath\":\"$REPO/.github/workflows/ci.yml\"}"
agy allow write_to_file "{\"TargetFile\":\"$REPO/app.py\",\"CodeContent\":\"see ~/.ssh and .env\"}"
agy allow run_command   '{"CommandLine":"make test"}'

finish
