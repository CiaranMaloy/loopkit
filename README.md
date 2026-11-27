# loopkit

Self-improving dev loop toolkit for `agy` (Antigravity CLI) + `claude` (Claude Code). Everything runs directly on the host `homeserver` as user `cm`: agents work in `~/work/<repo>`, and this toolkit lives only at `$HOME/work/loopkit/`. Hooks and commands always refer to it as `$HOME/work/loopkit/...`.

**Production is not on the host.** Existing production deployments stay where they are (for `claw-hello`: the `homeserver-deploy` GitHub runner deploys it into the `agents` Incus VM at `10.77.0.10:8081`, served on `:9081`). The loop and setup never change existing deployments, runners or `tailscale serve` routes; only new environments may be created (Staging deploys the same way as production: a human-owned `deploy-staging` workflow on the same runner into the VM; claw-hello staging is `10.77.0.10:8281`, served on `:9281`). `check-live.sh` watches production health (`live-urls.conf`).

Run `./test-all.sh` after any change.

## Components
| File | Purpose |
|---|---|
| `engine.sh` | Unified runner for `claude -p` / `agy -p` with `high`/`fast` model tiers, automatic quota fallback, turn/spend caps, and JSONL traces in `loop-logs/traces.jsonl`. |
| `review.sh` | Enforces deterministic-first `make test` precondition, captures `gh pr diff <PR>`, runs general or tiered `--role <role>` cross-model review (`agy` <-> `claude`), and posts findings via `gh pr comment`. |
| `checkpoint.sh` | Writes, reads, and resumes phase checkpoints in `loop-state/<run-id>.json`. |
| `golden.sh` | Runs the repository's `golden/` regression suite (10–20 human-agreed real cases). |
| `noqa-count.sh` | Fails if `# noqa` / `# type: ignore` count increases above `staging`/`main` or `.noqa-baseline`. |
| `protect-config.sh` | Dual-format `PreToolUse` hook (Antigravity camelCase + Claude Code snake_case) blocking edits to `.github/`, lint/type configs, and hook configs, and blocking any access to secrets, SSH/gh credentials, `*.env` files, and production data. Tests: `test-protect-config.sh`. |
| `post-edit-lint.sh` | Level 1 `PostToolUse` hook (`ruff format` + `ruff check --fix`) for Antigravity and Claude Code. |
| `stop-check.sh` | Level 2 `Stop` hook (`ruff check` + `mypy --strict` + changed-file tests, capped at 20 lines) with `continuationActive` guard. |
| `human-queue.sh` | Polls open `needs-human` issues (`--wait` supported), validates `done_check` against a strict read-only allowlist, runs with 30s timeout, closes & notifies on pass. |
| `notify.sh` | Send-only notifications reading `~/homeserver/secrets/loop-notify.env` (mode 600; Telegram, ntfy, or webhook). Never prints secrets. |
| `check-live.sh` | Curls every production URL in `live-urls.conf`; exits 1 and alerts via `notify.sh` if any is down. Run at the start and end of every phase and setup task. |
| `check-repo-rules.sh` | Read-only check of rulesets, CODEOWNERS, labels and bot identity for a repo. |
| `gate1-check.sh` | Report-only Gate 1 check for a PR (never merges). |
| `staging-check.sh` | After `bot-merge.sh`: waits for the `deploy-staging` run, checks the staging health URL, notifies the human with the link and a summary. |
| `bot-merge.sh` | The only script that uses the bot token; squash-merges into `staging` only. |
| `test-all.sh` | Runs shellcheck and every `tests/test-*.sh`. |
| `Makefile.template` | Gate 1 `make lint` and `make test` (`ruff`, `mypy --strict`, `pylint` duplicate-code, `bandit`, `shellcheck`, `hadolint`, `gitleaks`, `pytest`, `pip-audit`, `noqa-count`, `golden`). |
