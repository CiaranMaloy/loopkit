---
name: improvement-loop
description: >-
  Guides building, iterating on, reviewing, auditing, or promoting a software
  project through the 3-gate `agy` + `claude` self-improving development loop
  using `loopkit/`. Use when planning a new feature/project, running the
  cross-model review, user audit and triage, fixing FIX items, or promoting
  changes through Preview, Staging, and Production.
---

# Self-Improving Dev Loop (`agy` + `claude` + `loopkit/`)

> **Enforcement Notice:** This skill is **guidance only**. Every gate, safety boundary, and quality rule below must also be enforced mechanically by `loopkit/` scripts, pre/post/stop lifecycle hooks, GitHub Actions CI, and branch protection—never by prose alone.

Where things run (all on the host `homeserver`, as user `cm`):
- **Agents** (`claude` and `agy`) run directly on the host, each in its repo checkout at `~/work/<repo>`.
- **Toolkit:** `loopkit` lives only at `$HOME/work/loopkit/` (`engine.sh`, `review.sh`, `checkpoint.sh`, `golden.sh`, `noqa-count.sh`, `protect-config.sh`, `post-edit-lint.sh`, `stop-check.sh`, `pre-push`, `install-git-hooks.sh`, `human-queue.sh`, `notify.sh`, `check-live.sh`, `live-urls.conf`, `check-repo-rules.sh`, `gate1-check.sh`, `bot-merge.sh`, `staging-check.sh`, `prune.sh`, `changelog.sh`, `install-host.sh`, `test-all.sh`, `Makefile.template`, `pre-commit-config.yaml.template`). Every hook and command refers to it as `$HOME/work/loopkit/...`. Agents never edit loopkit or this skill (the `PreToolUse` hook blocks it); the human maintains them.
- **Production (existing, unchanged):** each app's production keeps running where it is deployed today. For `claw-hello` that is the `openclaw-ciaran` Incus VM (`10.77.0.10`), not the separate `agents` VM (`10.10.164.x`): on every push to `main`, the GitHub self-hosted runner `homeserver-deploy` (inside the VM) runs `docker compose -p claw-hello up -d`, the app listens on `10.77.0.10:8081`, its data is in the VM at `/srv/apps/claw-hello/data`, and `tailscale serve` publishes it on `https://homeserver.tail74994d.ts.net:9081/`.
- **Staging (new, same path as production):** each app's Staging is deployed the same way its production is today. For `claw-hello`: a human-owned `deploy-staging` workflow runs on the same `homeserver-deploy` runner on every push to `staging`, `docker compose -p claw-hello-staging` in the `openclaw-ciaran` VM at `10.77.0.10:8281` (data in the VM at `/srv/apps/claw-hello-staging/data`), published on `https://homeserver.tail74994d.ts.net:9281/`. The runner itself is not changed.
- **Preview:** a host Docker Compose project `-p <app>-preview` with its own `compose.preview.yaml` override, or an existing preview route (for `claw-hello`, `:9181 -> 10.77.0.10:8181`).
- **Existing production is never changed.** Existing deployments, GitHub runners and `tailscale serve` routes are never changed by the loop or during setup. Only *new* environments (a new Staging slot or a Preview) may be created, and their workflows and routes are created by the human. Moving production from the `openclaw-ciaran` VM to the host is a separate migration the human plans.
- **Production health:** `loopkit/check-live.sh` checks every production URL in `$HOME/work/loopkit/live-urls.conf` (human-edited) and alerts the human through `notify.sh` if any is down.

### Before the first run on a repo (human)
0. `"$HOME/work/loopkit/check-live.sh" --phase setup-start` passes, and is run again at the end of every setup task. Setup never touches existing deployments, runners or `tailscale serve` routes.
1. `"$HOME/work/loopkit/test-all.sh"` passes (toolkit healthy), and the host is set up with `"$HOME/work/loopkit/install-host.sh"` (run once by the human: it shows the change, then `--apply` sets claude's user-level `"permissions.defaultMode": "auto"`, keeping every other setting and writing a backup). Headless claude runs in auto mode: `engine.sh` always passes `--permission-mode auto`, so author and reviewer calls never depend on settings. `permissions.deny` rules and the repo's `PreToolUse` hook (`protect-config.sh`) still apply in auto mode.
2. `"$HOME/work/loopkit/check-repo-rules.sh" <owner/repo>` passes (rulesets, CODEOWNERS, labels, bot identity). It is read-only; fix any FAIL on github.com.
3. The repo has the hook configs for both engines from [references/lint-and-hooks.md](./references/lint-and-hooks.md), a `Makefile` from `Makefile.template`, `.loop/` in `.gitignore`, and the lint gate: `"$HOME/work/loopkit/install-git-hooks.sh"` in the clone (pre-push hook that runs `make lint` before every push, plus `.pre-commit-config.yaml` from `pre-commit-config.yaml.template`, committed in a PR). `pre-commit` must be installed on the host (`uv tool install pre-commit`).
4. Staging slot (human): add `.github/workflows/deploy-staging.yml` and `compose.staging.yaml` from [references/project-scaffold.md](./references/project-scaffold.md) (same `homeserver-deploy` runner as production, project `<app>-staging`, its own container name, image tag, port `828N` and data folder), and the `tailscale serve` route `928N -> http://10.77.0.10:828N`. Check `tailscale serve status` first and never replace a route that serves something else.
5. Start the agent from the repo, with `GH_BOT_TOKEN` exported or `gh` logged in as the bot account (see [references/gates-and-checks.md](./references/gates-and-checks.md), "Starting a run").

## Core Architecture

### Two-Engine Split & Cross-Model Rule
- **Author != Reviewer:** whichever engine (`claude` or `agy`) writes a change, the **other** engine reviews it, plays the user and triages the findings.
- **Single call gateway:** every model call goes through `loopkit/engine.sh <claude|agy> <profile> <prompt-file> [high|fast]`. It runs `loopkit/prune.sh` first, maps `high` (Opus / Gemini High) vs `fast` (Sonnet / Gemini Flash), retries transient rate limits (429, 503, overloaded) after 30 s, 60 s and 120 s, falls back once to the other engine only on real quota exhaustion, judged from the engine's exit code, stderr or structured error and never from the model's answer (but if that other engine is the author of the work being reviewed, audited or triaged, it stops instead of falling back, exits 75 and notifies the human with the exact error line, which is also in the trace; `review.sh` sets `LOOP_AUTHOR_ENGINE` for this), enforces `MAX_TURNS`, `MAX_BUDGET_USD` and `PRINT_TIMEOUT`, and appends a JSONL trace to `.loop/traces.jsonl` (tokens and cost only with `OUTPUT_FORMAT=json`).

### Run output (small on purpose)
- Everything a run produces goes in `.loop/runs/<run-id>/` (gitignored), **at most 4 files**: `plan.md`, `review.md`, `user-audit.md`, `triage.md`. Formats: [references/findings-format.md](./references/findings-format.md).
- Only `plan.md` (in the plan PR) and the PR body are committed. Deferred findings become one line each in the repo's `BACKLOG.md`.
- `loopkit/prune.sh` (run by `engine.sh` at the start of every run) keeps the last 3 runs in `.loop/runs` and the last 2 dated folders in `~/work/loopkit-audit`, and deletes older ones.
- **One task per PR into `staging`.**

### Environments & Ports (Project Slot `N`)
| Environment | Branch | Runs on (port) | Tailnet Port | Data Directory |
|---|---|---|---|---|
| **Preview** | Feature branch (`agy/*` or `claude/*`) | Host `127.0.0.1:818N` (`-p <app>-preview`), or an existing preview route | `:918N` | Ephemeral / preview-only |
| **Staging** | `staging` | New, same path as production: `deploy-staging` workflow on the `homeserver-deploy` runner into the `openclaw-ciaran` VM, `10.77.0.10:828N` | `:928N` | `/srv/apps/<app>-staging/data` inside the VM (isolated from production) |
| **Production** | `main` | **Existing deployment, unchanged** (`claw-hello`: `openclaw-ciaran` VM `10.77.0.10:808N`) | `:908N` (existing route) | Inside the existing deployment (`claw-hello`: VM `/srv/apps/claw-hello/data`). `/srv/prod/<app>/data` is reserved for production on the host after the human's migration. |

Every environment is its own Docker Compose project with its own container name, image tag, port and data folder. The human publishes new environments with a `tailscale serve` route (see [references/project-scaffold.md](./references/project-scaffold.md)). Existing routes (for `claw-hello`: `:9081 -> 10.77.0.10:8081` and `:9181 -> 10.77.0.10:8181`) stay as they are. Staging and production data are never shared.

### Checkpoints
After every phase, `loopkit/checkpoint.sh write <run-id> <phase> <iteration>` records state in `.loop/state/<run-id>.json`; on resume, `loopkit/checkpoint.sh resume <run-id>` says where to continue. Phases: `plan`, `build`, `review`, `user-audit`, `triage`, `fix`, `gate-1`, `gate-2-3`, `release`.

---

## Phase Sequence

**Every phase starts and ends with a production health check:** `"$HOME/work/loopkit/check-live.sh" --phase <phase>-start` before the phase and `--phase <phase>-end` after it (before writing the checkpoint). If it fails, it has already alerted the human through `notify.sh`: stop, open a `needs-human` + `human:decision` issue, and do not continue or try to fix production.

### 1. Plan
1. Write one `.loop/runs/<run-id>/plan.md`: goal, scope, tasks (each tagged `engine: claude` or `engine: agy`), and requirements with stable IDs (`REQ-NNN`) and checkable acceptance criteria (`AC-NNN`).
2. Create or extend `golden/` with **5–20 real cases, sized to the app**, and human-agreed expected outputs (see [references/project-scaffold.md](./references/project-scaffold.md)).
3. Commit `plan.md` (repo root) in its own plan PR into `staging` and open a `needs-human` + `human:decision` issue linking it. The human approves by labelling the issue `approved` and merging the plan PR; write no implementation code before that.
4. Write checkpoint `plan`.

### 2. Build (Tests First)
1. Branch from `staging` (`agy/<slug>` or `claude/<slug>`), one task per branch and PR.
2. For each task, **write failing tests from its `AC-NNN` acceptance criteria first**, then implement until they pass.
3. Add explicit type annotations for every function's inputs and return value.
4. Enforce linting at three levels (see [references/lint-and-hooks.md](./references/lint-and-hooks.md)):
   - **After each edit:** `ruff format` + `ruff check --fix` on the edited file (`loopkit/post-edit-lint.sh`).
   - **End of each turn:** `ruff check` + `mypy --strict` + changed-file tests, capped at 20 lines (`loopkit/stop-check.sh`).
   - **Every commit and every push:** the pre-commit hook runs `.pre-commit-config.yaml` on staged files, and the pre-push hook (`loopkit/pre-push`) runs `make lint` (`pre-commit run --all-files` + duplicate-code, `bandit`, `semgrep`) and refuses the push if it fails. `gh pr create` is refused until the branch is pushed through that gate. Never skip it (`--no-verify`, `SKIP=`, `core.hooksPath`); the guard blocks those.
   - **Before review:** `make check`, the one gate command and the required CI check: `make lint`, then the tests (with `Makefile.template`: `pytest` + `pip-audit` + `loopkit/noqa-count.sh` + `loopkit/golden.sh`). Never use `make test` alone as the gate: in some repos (e.g. `claw-hello`) it skips lint.
5. Open the PR into `staging` and write checkpoint `build`.

### 3. Review (one pass, other model)
1. `loopkit/review.sh --run <run-id> <PR>` runs `make check` first and stops without any model call if it fails. Then the **other** engine does **one** review with one combined checklist: correctness against the AC, security, tests that would actually fail if the code were broken, and maintainability. It writes `review.md`, at most one page.
2. Write checkpoint `review`.

### 4. User audit (one persona, other model)
1. Uses Playwright (headless Chromium) and `axe-core`. If `npx playwright --version` fails on the host, run them in a throwaway container of the existing image instead: `docker run --rm --network host --entrypoint node mcr.microsoft.com/playwright/mcp:latest ...` (no mounts, `axe-core` installed with npm inside the container). This needs no `needs-human` issue. The guard allows `docker run` only in that form; any other image, a mount, `--privileged` or a production port (808N/908N) is refused. The audit URL is the preview (818N) or staging (828N), never production.
2. `loopkit/review.sh --user-audit --url http://127.0.0.1:818N/ --run <run-id> <PR>`: the **other** engine picks **one** realistic user persona from `plan.md`, drives the preview with Playwright as that user, runs an `axe-core` check on each page, and writes `user-audit.md`: the top 10 issues at most, one page. Accept the AI-generated code as it is; the audit judges what the user experiences, not style.
3. Write checkpoint `user-audit`.

### 5. Triage
1. `loopkit/review.sh --triage --run <run-id> <PR>`: the reviewer model compares `review.md` and `user-audit.md` against `plan.md` and labels every finding:
   - **FIX** — breaks an AC/REQ, security, data loss, or a Blocker/Major UX problem
   - **DEFER** — real but out of scope: one line in `BACKLOG.md`
   - **DROP** — not in the plan, cosmetic, or taste
2. It writes `triage.md`, appends DEFER lines to `BACKLOG.md`, and puts the FIX items plus a one-line DEFER/DROP count in the PR body.
3. Write checkpoint `triage`.

### 6. Fix
1. Fix **FIX items only**: one commit and one regression test per item, then `make check`.
2. Re-run only what failed (`review.sh` if a FIX came from the review, `--user-audit` if it came from the user audit), then `--triage` again.
3. **Never invent domain facts** (recipe quantities, legal wording, pricing, credentials): open a `needs-human` issue instead. Pause with `loopkit/human-queue.sh --wait <owner/repo>` while blocking `needs-human` items are open.
4. **Stop** when no FIX items remain, when an iteration makes no progress (the FIX count did not drop), or after **2 iterations**. FIX items still open then go to the human as a `needs-human` + `human:decision` issue.
5. Write checkpoint `fix`.

### 7. Gate 1 (Automated -> Staging, merged by the bot)
1. Verify directly with commands (never trust prose reports): run `"$HOME/work/loopkit/gate1-check.sh" <PR> <run-id>` from the repo. It is report-only and checks ([references/gates-and-checks.md](./references/gates-and-checks.md)):
   - CI checks on the PR are green
   - `make check` passes locally (lint, then the tests, including `golden/` and `noqa-count.sh`)
   - The run's `triage.md` has no FIX items left
   - Zero unresolved PR review threads
   - `# noqa` / `# type: ignore` count has not increased
2. Only if it passes, the bot **merges its own PR into `staging`** with `"$HOME/work/loopkit/bot-merge.sh" <PR>` (squash merge, bot identity only). Never push directly to `staging`, and never run `gh pr merge` yourself (the hook blocks both). `bot-merge.sh` uses `GH_BOT_TOKEN` when it is exported by whoever launches the loop, otherwise the ambient `gh` login; never the human's personal login. It refuses any base other than `staging` and never prints the token. Agents never open `~/homeserver/secrets/` and never reference the token variable in a shell command. **Token rules** (checked by `loopkit/check-repo-rules.sh`): a **fine-grained** personal access token for the bot account is preferred: repository access limited to the app repos only, permissions limited to **Contents: write** and **Pull requests: write** (plus the read-only Metadata permission GitHub always adds), **no** Administration or other admin rights, and an expiry of **90 days or less**. A classic token is accepted (a WARN, not a FAIL) only if the bot account has Write, not Admin, on the repo and the token expires in 90 days or less; Admin rights or no expiry are a FAIL. If `GH_BOT_TOKEN` is not exported, `bot-merge.sh` merges as the ambient `gh` login, but only after checking that it is not the human (`CiaranMaloy`, or `LOOP_HUMAN_LOGIN`) and has Write, not Admin; otherwise it refuses (exit 4).
3. The merge triggers the `deploy-staging` workflow, which deploys Staging the same way production is deployed (runner into the `openclaw-ciaran` VM). Run `"$HOME/work/loopkit/staging-check.sh" --url https://homeserver.tail74994d.ts.net:928N/health --summary "<PR #, what changed, FIX items fixed>"`: it waits for that run, checks the health URL, and notifies the human through `notify.sh` with the staging link and the summary. If it fails it has already alerted the human: open a `needs-human` + `human:decision` issue (never touch the deployment), or treat an app bug as a FIX item for Phase 6.
4. **Circuit breaker:** After **3 failed Gate 1 cycles**, stop and open a `needs-human` + `human:decision` issue.
5. Write checkpoint `gate-1`.

### 8. Gates 2 + 3 (`staging` -> `main` PR = the human's approval)
1. Open the **`staging` -> `main` promotion PR** (or update the one already open) with the staging link and the changelog from `"$HOME/work/loopkit/changelog.sh"` (one line per squash-merged PR since the last promotion), plus a `needs-human` + `human:merge` issue pointing to it. This PR is the human's approval; there is no separate staging-test issue or label.
2. The PR body tells the human: merge with **Create a merge commit** (never squash or rebase), and keep `staging` (never delete it). Comment `bug: <what is wrong>` to send it back.
3. Any `bug:` comment from the human on that PR reopens the fix loop: run `review.sh --triage --bugs-from <promotion PR>` on a new feature PR (every `bug:` becomes a FIX item, `HUM-NNN`), run Phase 6, pass Gate 1 again, then post a short summary comment on the promotion PR (it picks up the new commits by itself; refresh its changelog).
4. **The bot never merges into `main`** (`bot-merge.sh` refuses it and the hook blocks `gh pr merge`). Wait for the human to merge. Write checkpoint `gate-2-3` while waiting.
5. After the human merges, the existing deploy workflow deploys production; the loop never deploys, restarts or re-routes it. Verify with `"$HOME/work/loopkit/check-live.sh" --phase release`, notify via `loopkit/notify.sh`, tear down a host Preview the loop created (`-p <app>-preview`), and write checkpoint `release`. If `check-live.sh` fails, open a `needs-human` + `human:decision` issue; never touch production to fix it.

---

## Hard Safety Rules (Backed by Hooks & CI)
Agents must **never**:
- Modify `.github/` workflows, branch protection rules, or lint/type-check/hook configs
- Skip or weaken the lint gate: `--no-verify`, `git commit -n`, `SKIP=`, `core.hooksPath`, git aliases, or editing `.git/hooks/`, `.git/config` or `.pre-commit-config.yaml`
- Write to GitHub through `gh api` (`POST`/`PUT`/`PATCH`/`DELETE`, fields, GraphQL mutations); use `gh pr` / `gh issue` commands, and `loopkit/bot-merge.sh` to merge
- Push directly to `main` / `master` / `staging`, force-push, or delete `main` / `master` / `staging`
- Merge any PR except through `loopkit/bot-merge.sh` (feature -> `staging`, squash); never merge into `main`
- Change GitHub rulesets, branch protection, repo settings or secrets
- Edit `loopkit/` or this skill
- Use the bot token other than through `loopkit/bot-merge.sh`
- Change existing deployments, GitHub runners or `tailscale serve` routes, or run `tailscale serve`, `incus`, `systemctl` or `docker compose` against production (only `<app>-staging` / `<app>-preview` compose projects are theirs). These are always `needs-human` + `human:decision` items
- Print, echo, log, or commit secrets or tokens
- Share production data directories with Preview or Staging
- Widen their own permissions, hook allowlists, or spend/turn caps
- Read, list, or change `~/homeserver/secrets/`, `~/.ssh/`, `~/.config/gh/`, `~/.git-credentials`, any `*.env` / `.env.*` file (templates such as `.env.example` excepted), agent login tokens, the environment (`env`, `printenv`, `declare -p`, `/proc/*/environ`), or production data under `/srv/prod/`
- `ssh`/`scp` into the VMs, or `docker run` with host mounts of `/`, `$HOME`, credentials or production data

Enforce these via `loopkit/protect-config.sh` in each engine's `PreToolUse` hook, declarative deny lists where an engine has them, the `loopkit/pre-push` lint gate, CI checks, and GitHub rulesets (verified read-only by `loopkit/check-repo-rules.sh`); see [references/lint-and-hooks.md](./references/lint-and-hooks.md). The agent guard is a speed bump; required CI checks are the gate. The guard is best-effort pattern matching: its **Residual risk** section lists what it cannot stop and the controls that cover those cases (rulesets, a token without `workflow` scope, Write-not-Admin access, root-owned `/srv/prod`).

---

## Reference Index
- [findings-format.md](./references/findings-format.md) — The run folder, formats of `plan.md`, `review.md`, `user-audit.md`, `triage.md` and `BACKLOG.md`, the PR body block, and the checkpoint schema.
- [gates-and-checks.md](./references/gates-and-checks.md) — Repo prerequisites (`check-repo-rules.sh`), starting a run, production health (`check-live.sh`), Gate 1 (`gate1-check.sh`, `bot-merge.sh`, `staging-check.sh`), the `staging` -> `main` promotion PR (Gates 2+3, `changelog.sh`), GitHub labels, `needs-human.md` template, and `done_check` allowlist/denylist.
- [lint-and-hooks.md](./references/lint-and-hooks.md) — Ruff/mypy/duplicate-code config, lint levels (after each edit, end of turn, commit and push gate, `make check`), hook configs for both engines, `protect-config.sh` rules and residual risk, tests (`test-all.sh`), and gradual adoption.
- [project-scaffold.md](./references/project-scaffold.md) — `Makefile`, `.gitignore`, `compose.staging.yaml`, `deploy-staging.yml` outline, `golden/` layout, and `tailscale serve` mapping.

---

## Future: sandboxing
Agents may later move into a VM or an engine's own sandbox. Nothing in this skill depends on that yet.
