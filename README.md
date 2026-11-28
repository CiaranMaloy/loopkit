# loopkit

Self-improving dev loop toolkit for `agy` (Antigravity CLI) + `claude` (Claude Code). Everything runs directly on the host `homeserver` as user `cm`: agents work in `~/work/<repo>`, and this toolkit lives only at `$HOME/work/loopkit/`. Hooks and commands always refer to it as `$HOME/work/loopkit/...`.

**Production is not on the host.** Existing production deployments stay where they are (for `claw-hello`: the `homeserver-deploy` GitHub runner deploys it into the `openclaw-ciaran` Incus VM at `10.77.0.10:8081`; the separate `agents` VM is `10.10.164.x`, served on `:9081`). The loop and setup never change existing deployments, runners or `tailscale serve` routes; only new environments may be created (Staging deploys the same way as production: a human-owned `deploy-staging` workflow on the same runner into the VM; claw-hello staging is `10.77.0.10:8281`, served on `:9281`). `check-live.sh` watches production health (`live-urls.conf`).

The improvement-loop skill is versioned here in `skill/improvement-loop/`; `~/.gemini/config/skills/improvement-loop` and `~/.claude/skills/improvement-loop` are symlinks to it.

Run `./test-all.sh` after any change.

## Components
| File | Purpose |
|---|---|
| `engine.sh` | Unified runner for `claude -p` / `agy -p` with `high`/`fast` model tiers, retries for transient rate limits (30/60/120 s), one fallback on real quota exhaustion (read only from exit code, stderr or a structured JSON error, never the model's answer; the exact error line goes into the trace), turn/spend caps, and JSONL traces in `.loop/traces.jsonl`; runs `prune.sh` first. A fallback that would make the author (`LOOP_AUTHOR_ENGINE`) review its own work stops (exit 75) and notifies instead. claude always runs with `--permission-mode auto`. |
| `review.sh` | The three cross-model passes (`agy` <-> `claude`), each writing one file to `.loop/runs/<run-id>/`: one combined code review (`review.md`), one user audit with Playwright + axe-core (`--user-audit`, `user-audit.md`), and triage into FIX/DEFER/DROP (`--triage`, `triage.md`, `BACKLOG.md`, PR body). Review and user audit run `make check` first; the user audit falls back to the `mcr.microsoft.com/playwright/mcp` image and never targets production ports. |
| `prune.sh` | Keeps the last 3 runs in `.loop/runs` and the last 2 dated folders in `~/work/loopkit-audit`. |
| `changelog.sh` | Changelog for the `staging` -> `main` promotion PR: one line per squash-merged PR since the last promotion. |
| `checkpoint.sh` | Writes, reads, and resumes phase checkpoints in `.loop/state/<run-id>.json`. |
| `golden.sh` | Runs the repository's `golden/` regression suite (5–20 human-agreed real cases, sized to the app). |
| `noqa-count.sh` | Fails if `# noqa` / `# type: ignore` count increases above `staging`/`main` or `.noqa-baseline`. |
| `protect-config.sh` | Dual-format `PreToolUse` hook (Antigravity camelCase + Claude Code snake_case) blocking edits to `.github/`, lint/type configs, `pyproject.toml` lint/type/test settings (by any route) and hook configs, and blocking any access to secrets, SSH/gh credentials, `.env`/`.env.*` files (also through globs and symlinks), searches rooted above a secrets folder, the environment and production data; blocks pushes to main/staging, `gh api` writes, lint-gate bypasses and production infrastructure. Fails closed on a crash. Tests: `test-protect-config.sh`. |
| `post-edit-lint.sh` | Level 1 `PostToolUse` hook (`ruff format` + `ruff check --fix`) for Antigravity and Claude Code; runs only after edit tools, never after reads. |
| `pre-push` | Git pre-push hook (the lint gate): refuses main/master/staging, pushes only the checked-out committed state, runs `make lint`. |
| `install-git-hooks.sh` | Installs the lint gate in a clone: `pre-push` symlink, `pre-commit install`, `.pre-commit-config.yaml` from the template. |
| `pre-commit-config.yaml.template` | Local `language: system` hooks: ruff, ruff format --check, mypy --strict, shellcheck, hadolint, gitleaks. |
| `stop-check.sh` | Level 2 `Stop` hook (`ruff check` + `mypy --strict` + changed-file tests, capped at 20 lines) with `continuationActive` guard. |
| `human-queue.sh` | Polls open `needs-human` issues (`--wait` supported), validates `done_check` against a strict read-only allowlist, runs with 30s timeout, closes & notifies on pass. |
| `notify.sh` | Send-only notifications reading `~/homeserver/secrets/loop-notify.env` (mode 600; Telegram, ntfy, or webhook). Never prints secrets. |
| `check-live.sh` | Curls every production URL in `live-urls.conf`; exits 1 and alerts via `notify.sh` if any is down. Run at the start and end of every phase and setup task. |
| `check-repo-rules.sh` | Read-only check of rulesets, CODEOWNERS, labels and bot identity for a repo. |
| `gate1-check.sh` | Report-only Gate 1 check for a PR: `make check`, no FIX items left in the run's `triage.md`, and `bot-merge.sh --dry-run` (never merges). |
| `staging-check.sh` | After `bot-merge.sh`: waits for the `deploy-staging` run, checks the staging health URL, notifies the human with the link and a summary. |
| `bot-merge.sh` | The only script that uses the bot token; squash-merges into `staging` only. Uses `GH_BOT_TOKEN`, else the ambient `gh` login; either must not be the human and must have Write, not Admin. |
| `install-host.sh` | Host setup, run once by the human: merges `"permissions.defaultMode": "auto"` into `~/.claude/settings.json` (keeps other keys, backs up, prints a diff; changes nothing without `--apply`). |
| `test-all.sh` | Runs shellcheck and every `tests/test-*.sh`. |
| `Makefile.template` | Gate 1 `make lint` (`pre-commit run --all-files`, then `pylint` duplicate-code, `bandit`, `semgrep`) and `make test` (+ `pytest`, `pip-audit`, `noqa-count`, `golden`). |
