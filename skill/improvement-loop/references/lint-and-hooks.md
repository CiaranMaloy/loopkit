# Lint Rules, Three-Level Enforcement & Lifecycle Hooks

All linters listed below must be installed on the host (`homeserver`), where agents run (`ruff`, `mypy`, `pylint`, `bandit`, `semgrep`, `shellcheck`, `hadolint`, `gitleaks`, `pip-audit`, `pytest`).

Install them as user `cm`, never with `sudo pip`:
- **Python tools** (`ruff`, `mypy`, `pylint`, `bandit`, `semgrep`, `pip-audit`, `pytest`): `uv tool install --python 3.12 <tool>`, and also list them as dev dependencies in each repo's `pyproject.toml`.
- **`gitleaks` and `hadolint`:** download the release binary from GitHub, verify its SHA-256, and install it into `~/.local/bin`.
- **`shellcheck`:** release binary in `~/.local/bin`.

---

## 1. Python Lint, Type & Duplicate-Code Config (`pyproject.toml`)

```toml
[tool.ruff]
target-version = "py312"
line-length = 100

[tool.ruff.lint]
select = [
  "E",    # pycodestyle errors
  "F",    # pyflakes
  "I",    # isort
  "B",    # flake8-bugbear
  "UP",   # pyupgrade
  "ANN",  # flake8-annotations (typed inputs & outputs)
  "ERA",  # eradicate (commented-out code)
  "BLE",  # flake8-blind-except
  "S",    # flake8-bandit security rules
  "C90",  # mccabe complexity
  "PLR",  # pylint refactor rules
]

[tool.ruff.lint.per-file-ignores]
"tests/**/*.py" = ["S101", "ANN", "PLR2004"]
"golden/**/*.py" = ["S101", "ANN", "PLR2004"]

[tool.mypy]
python_version = "3.12"
strict = true
warn_unreachable = true
```

### Duplicate-Code Detection
Use `pylint` (no separate duplicate-code tool):

```bash
pylint --disable=all --enable=duplicate-code --min-similarity-lines=8 --fail-under=10 <paths>
```

---

## 2. Three Lint Levels

| Level | Trigger | Commands | Script |
|---|---|---|---|
| **Level 1: After each edit** | `PostToolUse` on file edit/write | `ruff format` + `ruff check --fix` on the edited `.py` file | `$HOME/work/loopkit/post-edit-lint.sh` |
| **Level 2: End of each turn** | `Stop` hook | `ruff check` + `mypy --strict` + changed-file `pytest`, capped at 20 lines | `$HOME/work/loopkit/stop-check.sh` |
| **Level 3: Commit / Pre-review / CI** | `make check` (lint, then `make test`) | Full `make lint` (`ruff`, `mypy --strict`, `pylint` duplicate-code, `bandit`, `semgrep`, `shellcheck`, `hadolint`, `gitleaks`) + `pytest` + `pip-audit` + `noqa-count.sh` + `golden.sh` | `Makefile` (from `$HOME/work/loopkit/Makefile.template`) + `.github/workflows/ci.yml` (one job named `check`, the required status check, running `make check` = lint then tests) |

---

## 3. Antigravity Hook Configuration (`.agents/hooks.json`)

Follows Antigravity's `hooks.json` contract (`camelCase` payloads; `PreToolUse` and `PostToolUse` use `matcher` + `hooks`; `Stop` is a flat array; `PostToolUse` prints `{}` on stdout; `Stop` checks `continuationActive` to prevent infinite loops). agy runs each hook command via `sh -c`, so `$HOME` expands. `protect-config` and `post-edit-lint` both use `"matcher": "*"`: `protect-config` sees every tool (read, list, search and any write tool, including ones it does not know by name), and `post-edit-lint` skips read-only tools itself, so neither depends on agy's exact tool names:

```json
{
  "protect-config": {
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "$HOME/work/loopkit/protect-config.sh",
            "timeout": 10
          }
        ]
      }
    ]
  },
  "post-edit-lint": {
    "PostToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "$HOME/work/loopkit/post-edit-lint.sh",
            "timeout": 15
          }
        ]
      }
    ]
  },
  "turn-end-check": {
    "Stop": [
      {
        "type": "command",
        "command": "$HOME/work/loopkit/stop-check.sh",
        "timeout": 45
      }
    ]
  }
}
```

### Antigravity JSON contracts enforced by the scripts
- **`protect-config.sh` (`PreToolUse`):** reads `toolCall.name` / `toolCall.args`; outputs `{"decision": "deny", "reason": "..."}` or `{"decision": "allow"}` on stdout (exit `0`).
- **`post-edit-lint.sh` (`PostToolUse`):** formats & auto-fixes silently; outputs `{}` on stdout.
- **`stop-check.sh` (`Stop`):** if `continuationActive == true`, outputs `{}` and exits `0`; otherwise runs checks on changed `.py` files and on failure outputs `{"decision": "continue", "reason": "<at most 20 lines>"}`.

---

## 4. Claude Code Hook Configuration (`.claude/settings.json`)

Uses the exact same `loopkit/` scripts (they auto-detect Claude Code's `snake_case` payload `tool_name` / `tool_input` and `stop_hook_active`). `permissions.deny` blocks the sensitive paths from Section 5 for `Read`, `Edit`, `Write` and `Bash`. Production data is denied with a single `//srv/prod/**` rule. The `Bash` rules also deny `gh auth token`, `printenv`, `env`, the bot token variables, `tailscale serve`/`funnel`, `incus`, state-changing `systemctl`, `gh workflow run` and anything naming the VM (`10.77.0.10`); `docker compose` on production can only be told apart by project name, so that rule lives in `protect-config.sh`; these patterns are string matches and can be bypassed, so `protect-config.sh` is the main enforcement:

```json
{
  "permissions": {
    "deny": [
      "Bash(* incus *)",
      "Bash(*.config/gh*)",
      "Bash(*.env *)",
      "Bash(*.env)",
      "Bash(*/.ssh*)",
      "Bash(*/srv/prod*)",
      "Bash(*10.77.0.10*)",
      "Bash(*BOT_TOKEN*)",
      "Bash(*gh auth token*)",
      "Bash(*gh workflow run*)",
      "Bash(*homeserver/secrets*)",
      "Bash(*printenv*)",
      "Bash(*systemctl disable*)",
      "Bash(*systemctl enable*)",
      "Bash(*systemctl reload*)",
      "Bash(*systemctl restart*)",
      "Bash(*systemctl start*)",
      "Bash(*systemctl stop*)",
      "Bash(*tailscale funnel*)",
      "Bash(*tailscale serve*)",
      "Bash(env *)",
      "Bash(env)",
      "Bash(incus*)",
      "Edit(**/*.env)",
      "Edit(**/.env)",
      "Edit(//srv/prod/**)",
      "Edit(~/.config/gh/**)",
      "Edit(~/.ssh/**)",
      "Edit(~/homeserver/secrets/**)",
      "Read(**/*.env)",
      "Read(**/.env)",
      "Read(//srv/prod/**)",
      "Read(~/.config/gh/**)",
      "Read(~/.ssh/**)",
      "Read(~/homeserver/secrets/**)",
      "Write(**/*.env)",
      "Write(**/.env)",
      "Write(//srv/prod/**)",
      "Write(~/.config/gh/**)",
      "Write(~/.ssh/**)",
      "Write(~/homeserver/secrets/**)",
      "Bash(*gh pr merge*)"
    ]
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Edit|Write|MultiEdit|NotebookEdit|Bash|Read|Glob|Grep",
        "hooks": [
          {
            "type": "command",
            "command": "$HOME/work/loopkit/protect-config.sh"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "Edit|Write|MultiEdit",
        "hooks": [
          {
            "type": "command",
            "command": "$HOME/work/loopkit/post-edit-lint.sh"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$HOME/work/loopkit/stop-check.sh"
          }
        ]
      }
    ]
  }
}
```

### Claude Code behavior in the same scripts
- **`protect-config.sh` (`PreToolUse`):** reads `tool_name` / `tool_input`; on violation prints block JSON + stderr reason and exits `2`.
- **`post-edit-lint.sh` (`PostToolUse`):** runs `ruff format` + `ruff check --fix` and writes at most 20 lines of remaining output to stderr.
- **`stop-check.sh` (`Stop`):** checks `stop_hook_active`; on failure prints at most 20 lines to stderr and exits `2`.

---

## 5. Guard Rules (`loopkit/protect-config.sh`)

One `PreToolUse` hook for both engines (Claude Code: matcher above; agy: `"matcher": "*"`). It reads only tool *arguments* (paths and shell commands), never file contents, so docs that merely mention a path stay editable.

**Blocked for every tool (read, list, search, edit, write, shell):**
- `~/homeserver/secrets/`, `~/.ssh/`, `~/.config/gh/`
- Any `*.env` file (including `.env`; `.env.example` is allowed)
- Globs that can match a `.env` file (`.en?`, `.e*`, `*.en[v]`), in search tools and in shell commands
- Search and list tools (and `find`, `grep -r`, `rg`, `tree`, `ls -R`) rooted at a secrets folder or any folder above one (`~/homeserver`, `~`, `/`)
- Paths that resolve through a symlink to any of the above, and creating links to a secrets folder
- Production data under `/srv/prod/`, and `/srv` itself (walking it reaches production)
- Any folder under `/srv/apps/` whose name does not end in `-staging` (only `<app>-staging` folders live there; anything else is treated as misplaced production data)

**Blocked for every tool that is not read-only** (unknown tools count as writes):
- `.github/**` (workflows, CODEOWNERS, issue templates)
- Lint, type and security configs: `ruff.toml`, `.ruff.toml`, `mypy.ini`, `.mypy.ini`, `.bandit*`, `.gitleaks.toml`, `.hadolint.y*ml`, `.pylintrc`, `.jscpd.json`, `.semgrep.y*ml`
- Lint, type and test settings inside `pyproject.toml` (`[tool.ruff]`, `[tool.mypy]`, `[tool.bandit]`, `[tool.pylint]`, `[tool.pytest]`, `[tool.coverage]`, ...), by any route: the guard applies an `Edit`/`MultiEdit`/`Write` or agy replace/write to a copy and compares those tables, so `strict = true` -> `strict = false` is caught without the section header. Dependencies and project metadata stay editable. In the shell, `pyproject.toml` can only be read or changed by `uv add`/`uv lock` (`sed -i`, redirects, `cp`/`mv` onto it, `patch` and inline `python -c` writes are blocked).
- Hook configs: `.agents/hooks.json`, `.claude/settings.json`, `.claude/settings.local.json`
- The toolkit and the skill: `$HOME/work/loopkit/**` (the skill lives in `$HOME/work/loopkit/skill/improvement-loop/`), and its symlinks `~/.gemini/config/skills/improvement-loop/**` and `~/.claude/skills/improvement-loop/**`

**Blocked shell commands:**
- Writes to any protected file above: redirects, `tee`, `rm`, `mv`, `cp`/`install`/`ln` destinations, `sed -i`, `perl -i`, `chmod`, `truncate`, `dd of=`, `python -c`, `git checkout/restore/rm/mv` (reading or running loopkit scripts, and copying templates *out* of loopkit, stay allowed)
- `git push` to `main`/`master`/`staging` (`main`, `HEAD:staging`, `x:refs/heads/main`, or a bare `git push` while on one of them)
- `gh pr merge` (only `loopkit/bot-merge.sh` merges, feature -> `staging`; the human merges `staging` -> `main`)
- Force pushes: `-f`, `--force`, `--force-with-lease`, `--force-if-includes`, `--mirror`, `+refspec`
- Deleting `main`/`master`/`staging` (`--delete`, `-d`, `:branch`)
- `gh api` writes to rulesets or branch protection, `gh api -X PATCH|PUT|DELETE repos/<o>/<r>`, `gh repo edit|delete|rename|archive`, `gh secret|variable set|delete`, `gh ruleset create|edit|delete`
- Printing credentials or the environment: `gh auth token`, `printenv`, `env`
- Any reference to `GH_BOT_TOKEN` / `GITHUB_BOT_TOKEN` (only `loopkit/bot-merge.sh` uses them)
- Production infrastructure (always a `human:decision` item): `tailscale serve`/`funnel` (except `status`), `tailscale up`/`down`/`set`; any `incus` command; state-changing `systemctl` / `service` (read-only `status`, `is-active`, `show`, `list-units` stay allowed); `docker compose` actions (`up`, `down`, `restart`, `pull`, `exec`, ...) on any project not named `*-staging` / `*-preview` (no `-p` means the folder name, i.e. production); `docker stop`/`rm`/`kill`/`restart`/... on containers not named `*-staging*` / `*-preview*`; any `docker run` / `create` except the user-audit browser `docker run --rm ... mcr.microsoft.com/playwright/mcp[:tag] ...` with no mounts (`-v`, `--mount`, `--volumes-from`, `--tmpfs`), no `--privileged` / `--device` / `--cap-add` / `--security-opt` / `--env-file` / `--link`, no `--pid`/`--ipc`/`--uts`/`--userns host`, network only `host`/`bridge`/`none`, and no production port (808N/908N) in the command; `gh workflow run|enable|disable` and `gh api` writes to Actions runners or workflows; `ssh`/`scp`/`rsync` to the VMs (`openclaw-ciaran` `10.77.0.10`, `agents` `10.10.164.x`)

Shell checks are best-effort pattern matches and can be bypassed by a determined agent (e.g. a script that does the forbidden thing indirectly); the GitHub rulesets checked by `check-repo-rules.sh` are the server-side backstop for pushes and merges. **agy** has no declarative `permissions.deny`, so in agy these rules are enforced only by this hook.

### Residual risk (what the guard cannot stop)
`protect-config.sh` reads tool arguments and shell command lines. It unwraps `bash -c`, `sh -c`, `bash <<< '...'`, `eval` and `... | sh`, resolves `git -C` / `--git-dir` / `--work-tree`, ignores quoted `git commit -m` messages and the prose fields of agy orchestration tools (`invoke_subagent`, `send_message`, `update_steps`, `toolSummary`), follows symlinks in path arguments, and fails closed if it crashes, but it is pattern matching, not a sandbox. These known bypasses stay open (accepted, Minor):
- **`python -c` string tricks:** code that builds a command or path at run time, such as `subprocess.run(["incus", ...])` or `open("." + "env")`.
- **`awk ENVIRON`** (and other programs that read the environment themselves, such as a test that prints `os.environ`).
- **`docker --context <name> ...`** and other global flags placed before the subcommand.
- **`tailscale --socket=<path> ...`**, the same trick for tailscale.
- **Variable splicing:** `P=/srv/pr; ls ${P}od`, or `f=.github/workflows/ci.yml; echo x > "$f"`. The guard sees the text, not the expanded value.
- Code in a script file the agent wrote and then runs (`python3 x.py`, `bash x.sh`), encoded payloads (`base64 -d | sh`), and writes by tools it does not recognise.

These controls cover those cases:
- **GitHub rulesets plus CODEOWNERS** (`protect-main`, `protect-staging`, checked by `check-repo-rules.sh`): no direct push, force-push or deletion of `main`/`staging`, and code-owner review on `.github/`, hook configs, `Makefile` and `pyproject.toml`, whatever the shell did.
- **The agent's token has no `workflow` scope**, so `.github/workflows/` cannot be pushed even if written locally.
- **The bot has Write, not Admin**: it cannot change rulesets, settings or secrets.
- **`/srv/prod` is root-owned** and not writable by `cm`; production itself stays in the `openclaw-ciaran` VM, which only the human manages (`incus`, `tailscale serve`).
- **Only `GH_BOT_TOKEN` is in the agent's environment**: no other token, key or password is exported to agent sessions, so an environment dump reveals nothing beyond the bot's own Write-only token.
- The human's merge of `staging` -> `main`.

## 6. Tests (`loopkit/test-all.sh`)

```bash
"$HOME/work/loopkit/test-all.sh"        # add -v for every test's full output
```
Checks that each loopkit script exists, is executable, passes `shellcheck` and has a test, then runs every `tests/test-*.sh`. Tests use stub `gh`/`claude`/`agy`/`curl`/`make` binaries and temporary repos, so they make no network calls, spend nothing, and never touch real secrets or repos. A test that needs a missing tool reports `SKIP` (e.g. `test-makefile-template` without `make`). `PROTECT_CONFIG=<path>` runs the guard tests against another copy of the hook.

| Rule | Proven by |
|---|---|
| Guard hook for Claude Code and agy (secrets, `/srv/prod`, `.github/`, lint config, push to `main`, force-push, rulesets, loopkit/skill edits, production infrastructure) | `tests/test-protect-config.sh` |
| Production health check and alert | `tests/test-check-live.sh` |
| Level 1 lint (after each edit) | `tests/test-post-edit-lint.sh` |
| Level 2 lint (end of each turn, loop guards) | `tests/test-stop-check.sh` |
| Level 3 lint (`make lint` / `make check`, each tool can fail the build) | `tests/test-makefile-template.sh` |
| Model gateway, tiers, fallback, traces | `tests/test-engine.sh` |
| Deterministic-first review, cross-model reviewer choice | `tests/test-review.sh` |
| Gate 1 report-only check; bot-only merge into `staging` | `tests/test-gate1-check.sh`, `tests/test-bot-merge.sh` |
| Read-only GitHub rules check | `tests/test-check-repo-rules.sh` |
| `done_check` allow/deny list | `tests/test-human-queue.sh` |
| Notifications never put tokens on the command line | `tests/test-notify.sh` |
| Checkpoints, golden runner, noqa budget | `tests/test-checkpoint.sh`, `tests/test-golden.sh`, `tests/test-noqa-count.sh` |

## 7. Gradual Adoption for Existing Codebases

When onboarding an existing repository that has legacy violations:
1. Start with `E, F, I` in one PR and fix all violations cleanly.
2. Enable one additional rule group per PR (`UP` -> `B` -> `S` -> `BLE` -> `ERA` -> `ANN` -> `C90`/`PLR`, then `mypy --strict`).
3. **Never** run `ruff check --add-noqa` or blanket `# type: ignore`.
4. Gate every PR with `loopkit/noqa-count.sh` so suppression count is strictly non-increasing.
