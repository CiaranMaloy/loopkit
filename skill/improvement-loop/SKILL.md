---
name: improvement-loop
description: >-
  Guides building, iterating on, reviewing, auditing, or promoting a software
  project through the 3-gate `agy` + `claude` self-improving development loop
  using `loopkit/`. Use when planning a new feature/project, running cross-model
  reviews or synthetic-user studies, executing the shared fix loop, auditing
  against specs, or promoting changes through Preview, Staging, and Production.
---

# Self-Improving Dev Loop (`agy` + `claude` + `loopkit/`)

> **Enforcement Notice:** This skill is **guidance only**. Every gate, safety boundary, and quality rule below must also be enforced mechanically by `loopkit/` scripts, pre/post/stop lifecycle hooks, GitHub Actions CI, and branch protection—never by prose alone.

Where things run (all on the host `homeserver`, as user `cm`):
- **Agents** (`claude` and `agy`) run directly on the host, each in its repo checkout at `~/work/<repo>`.
- **Toolkit:** `loopkit` lives only at `$HOME/work/loopkit/` (`engine.sh`, `review.sh`, `checkpoint.sh`, `golden.sh`, `noqa-count.sh`, `protect-config.sh`, `post-edit-lint.sh`, `stop-check.sh`, `pre-push`, `install-git-hooks.sh`, `human-queue.sh`, `notify.sh`, `check-live.sh`, `live-urls.conf`, `check-repo-rules.sh`, `gate1-check.sh`, `bot-merge.sh`, `staging-check.sh`, `test-all.sh`, `Makefile.template`, `pre-commit-config.yaml.template`). Every hook and command refers to it as `$HOME/work/loopkit/...`. Agents never edit loopkit or this skill (the `PreToolUse` hook blocks it); the human maintains them.
- **Production (existing, unchanged):** each app's production keeps running where it is deployed today. For `claw-hello` that is the `openclaw-ciaran` Incus VM (`10.77.0.10`), not the separate `agents` VM (`10.10.164.x`): on every push to `main`, the GitHub self-hosted runner `homeserver-deploy` (inside the VM) runs `docker compose -p claw-hello up -d`, the app listens on `10.77.0.10:8081`, its data is in the VM at `/srv/apps/claw-hello/data`, and `tailscale serve` publishes it on `https://homeserver.tail74994d.ts.net:9081/`.
- **Staging (new, same path as production):** each app's Staging is deployed the same way its production is today. For `claw-hello`: a human-owned `deploy-staging` workflow runs on the same `homeserver-deploy` runner on every push to `staging`, `docker compose -p claw-hello-staging` in the `openclaw-ciaran` VM at `10.77.0.10:8281` (data in the VM at `/srv/apps/claw-hello-staging/data`), published on `https://homeserver.tail74994d.ts.net:9281/`. The runner itself is not changed.
- **Preview:** a host Docker Compose project `-p <app>-preview` with its own `compose.preview.yaml` override, or an existing preview route (for `claw-hello`, `:9181 -> 10.77.0.10:8181`).
- **Existing production is never changed.** Existing deployments, GitHub runners and `tailscale serve` routes are never changed by the loop or during setup. Only *new* environments (a new Staging slot or a Preview) may be created, and their workflows and routes are created by the human. Moving production from the `openclaw-ciaran` VM to the host is a separate migration the human plans.
- **Production health:** `loopkit/check-live.sh` checks every production URL in `$HOME/work/loopkit/live-urls.conf` (human-edited) and alerts the human through `notify.sh` if any is down.

### Before the first run on a repo (human)
0. `"$HOME/work/loopkit/check-live.sh" --phase setup-start` passes, and is run again at the end of every setup task. Setup never touches existing deployments, runners or `tailscale serve` routes.
1. `"$HOME/work/loopkit/test-all.sh"` passes (toolkit healthy).
2. `"$HOME/work/loopkit/check-repo-rules.sh" <owner/repo>` passes (rulesets, CODEOWNERS, labels, bot identity). It is read-only; fix any FAIL on github.com.
3. The repo has the hook configs for both engines from [references/lint-and-hooks.md](./references/lint-and-hooks.md), a `Makefile` from `Makefile.template`, and the lint gate: `"$HOME/work/loopkit/install-git-hooks.sh"` in the clone (pre-push hook that runs `make lint` before every push, plus `.pre-commit-config.yaml` from `pre-commit-config.yaml.template`, committed in a PR). `pre-commit` must be installed on the host (`uv tool install pre-commit`).
4. Staging slot (human): add `.github/workflows/deploy-staging.yml` and `compose.staging.yaml` from [references/project-scaffold.md](./references/project-scaffold.md) (same `homeserver-deploy` runner as production, project `<app>-staging`, its own container name, image tag, port `828N` and data folder), and the `tailscale serve` route `928N -> http://10.77.0.10:828N`. Check `tailscale serve status` first and never replace a route that serves something else.
5. Start the agent from the repo with `GH_BOT_TOKEN` exported (see [references/gates-and-checks.md](./references/gates-and-checks.md), "Starting a run").

## Core Architecture

### Two-Engine Split & Cross-Model Rule
- **Author != Reviewer / Auditor:** Whichever engine (`claude` or `agy`) writes a change, the **other** engine reviews and audits it.
- **Role separation:** Reviewers never fix their own findings; the fixer never grades its own work.
- **Single call gateway:** Route every model invocation through `loopkit/engine.sh <claude|agy> <profile> <prompt-file> [high|fast]`. It maps `high` (Opus / Gemini High) vs `fast` (Sonnet / Gemini Flash), handles automatic quota fallback (single retry on the alternate engine at the same tier), enforces per-run turn/spend caps (`MAX_TURNS`, `MAX_BUDGET_USD`, `PRINT_TIMEOUT`), and appends a JSONL trace (model, tier, phase, tokens, cost, duration, result) to `loop-logs/traces.jsonl`. Tokens and cost are only filled in with `OUTPUT_FORMAT=json` (they are `null` for text output).

### Environments & Ports (Project Slot `N`)
| Environment | Branch | Runs on (port) | Tailnet Port | Data Directory |
|---|---|---|---|---|
| **Preview** | Feature branch (`agy/*` or `claude/*`) | Host `127.0.0.1:818N` (`-p <app>-preview`), or an existing preview route | `:918N` | Ephemeral / preview-only |
| **Staging** | `staging` | New, same path as production: `deploy-staging` workflow on the `homeserver-deploy` runner into the `openclaw-ciaran` VM, `10.77.0.10:828N` | `:928N` | `/srv/apps/<app>-staging/data` inside the VM (isolated from production) |
| **Production** | `main` | **Existing deployment, unchanged** (`claw-hello`: `openclaw-ciaran` VM `10.77.0.10:808N`) | `:908N` (existing route) | Inside the existing deployment (`claw-hello`: VM `/srv/apps/claw-hello/data`). `/srv/prod/<app>/data` is reserved for production on the host after the human's migration. |

Every environment is its own Docker Compose project with its own container name, image tag, port and data folder. The human publishes new environments with a `tailscale serve` route (see [references/project-scaffold.md](./references/project-scaffold.md)). Existing routes (for `claw-hello`: `:9081 -> 10.77.0.10:8081` and `:9181 -> 10.77.0.10:8181`) stay as they are. Staging and production data are never shared.

### Checkpoints
After every completed phase, record state with `loopkit/checkpoint.sh write <run-id> <phase> <iteration> [summary-paths...]` into `loop-state/<run-id>.json`. On resume after an interruption, read `loopkit/checkpoint.sh resume <run-id>` and continue from the next unfinished phase instead of restarting. See [references/findings-format.md](./references/findings-format.md).

---

## Phase Sequence

**Every phase starts and ends with a production health check:** `"$HOME/work/loopkit/check-live.sh" --phase <phase>-start` before the phase and `--phase <phase>-end` after it (before writing the checkpoint). If it fails, it has already alerted the human through `notify.sh`: stop, open a `needs-human` + `human:decision` issue, and do not continue or try to fix production.

### 1. Spec & Plan
1. Author `plan.md`, `spec.md`, `tasks.md`, and `DESIGN.md`.
2. In `spec.md`, give every requirement a stable ID (`REQ-NNN`) and checkable acceptance criteria (`AC-NNN`).
3. In `tasks.md`, tag every task with `engine: claude` or `engine: agy`.
4. Create or extend `golden/` with **10–20 real cases** and human-agreed expected outputs (see [references/project-scaffold.md](./references/project-scaffold.md)).
5. Open a GitHub issue labeled `needs-human` + `human:decision` and wait for the `approved` label before writing implementation code.
6. Write checkpoint `spec-plan`.

### 2. Build (Tests First)
1. Branch from `staging` (`agy/<slug>` or `claude/<slug>`).
2. For each task, **write failing tests from its `AC-NNN` acceptance criteria first**, then implement until they pass.
3. Add explicit type annotations for every function's inputs and return value.
4. Enforce linting at three levels (see [references/lint-and-hooks.md](./references/lint-and-hooks.md)):
   - **After each edit:** `ruff format` + `ruff check --fix` on the edited file (`loopkit/post-edit-lint.sh`).
   - **End of each turn:** `ruff check` + `mypy --strict` + changed-file tests, capped at 20 lines (`loopkit/stop-check.sh`).
   - **Every commit and every push:** the pre-commit hook runs `.pre-commit-config.yaml` on staged files, and the pre-push hook (`loopkit/pre-push`) runs `make lint` (`pre-commit run --all-files` + duplicate-code, `bandit`, `semgrep`) and refuses the push if it fails. `gh pr create` is refused until the branch is pushed through that gate. Never skip it (`--no-verify`, `SKIP=`, `core.hooksPath`); the guard blocks those.
   - **Before review:** full `make test` (`make lint` + `pytest` + `pip-audit` + `loopkit/noqa-count.sh` + `loopkit/golden.sh`).
5. Write checkpoint `build`.

### 3. Cross-Model, Role-Based PR Review
1. **Deterministic-first precondition:** `loopkit/review.sh` **must** run and verify `make test` is green before invoking any LLM reviewer—exiting early with the test/lint failure so zero LLM tokens are spent reviewing code that fails deterministic checks (`ruff`, `mypy --strict`, `bandit`, `semgrep`, `gitleaks`, `pytest`). Accessibility checks with `axe-core` run in Phase 4.
2. Open a PR targeting `staging`.
3. Using the **opposite** engine to the PR author, run `loopkit/review.sh --role <role> <PR>` once for each of the 6 tiered roles in [references/review-roles.md](./references/review-roles.md), each in an isolated session that cannot see the other reviews:
   - **High tier** (Opus / Gemini High): `senior-engineer`, `security` (OWASP ASVS, Semgrep, gitleaks), `project-manager` (receives `plan.md` + `spec.md`)
   - **Fast tier** (Sonnet / Gemini Flash): `ux`, `design-engineer` (receives `DESIGN.md`), `legal-compliance` (copyright, third-party content/images, privacy, allergy/safety wording, licences)
4. If the repository is public, also include CodeRabbit findings.
5. Merge and de-duplicate findings into the unified schema ([references/findings-format.md](./references/findings-format.md)); hand valid findings to a single fixer in Phase 5.
6. Write checkpoint `review`.

### 4. Synthetic Users
1. Requires Playwright (headless Chromium) and `axe-core` on the host, where agents run; they are not installed by default. If `npx playwright --version` fails, open a `needs-human` + `human:decision` issue to install them instead of skipping this phase.
2. Run Playwright headless Chromium personas against Preview `:818N`, covering keyboard-only navigation, screen-reader / `axe-core` accessibility, mobile viewport, slow-network throttling, and edge-case load/inputs.
3. **Evidence-only rule:** Only demonstrable issues with concrete proof (reproduction steps, screenshot, record ID, or log excerpt) qualify as findings. Subjective opinions do not count.
4. Write `usability-study/iter-N/findings.md` and `usability-study/iter-N/summary.json` (on iteration 2+, include the `"Previous items: FIXED / STILL OPEN / REGRESSED"` section).
5. Write checkpoint `synthetic-users`.

### 5. Shared Fix Loop
1. Feed **all** finding sources into one shared fix pass: PR review, synthetic users, plan audit, and human `bug:` comments.
2. Make **one commit and one regression test per finding**, then re-run `make test` directly.
3. **2-strike escalation:** If one engine fails to fix the same failing test or finding **twice in a row**, automatically hand the `git diff` + error trace to the **other** engine instead of letting the first model loop on it.
4. **Never invent domain facts** (e.g., recipe quantities, legal wording, pricing, credentials). Open a `needs-human` issue instead.
5. Pause with `loopkit/human-queue.sh --wait <owner/repo>` whenever blocking `needs-human` items (such as secrets or decisions) are open.
6. **Stop conditions (whichever comes first):**
   - `blocker == 0` and `major == 0` across active findings, **or**
   - a pass fixes nothing, **or**
   - **6 iterations** maximum.
7. Write checkpoint `fix-loop`.

### 6. Plan Audit
1. The **other** model runs an independent, strictly read-only audit against `plan.md`, `spec.md`, and `DESIGN.md`.
2. Assign every `REQ-NNN` a status (`MET` / `PARTIAL` / `NOT-MET` / `CONFLICT` / `NOT-YET-DUE`) backed by concrete evidence.
3. Always audit: third-party network calls, `robots.txt` compliance, `gitleaks` across full git history, auth and token handling, `pip-audit`, build-vs-buy drift (home-built code where the plan specifies an external service), and design fidelity.
4. Write `plan-audit/iter-N/findings.md` and `plan-audit/iter-N/summary.json`. If the plan itself appears wrong, raise a `human:decision` question—**never edit the plan unilaterally**.
5. Write checkpoint `plan-audit`.

### 7. Gate 1 (Automated -> Staging, merged by the bot)
1. Verify directly with commands (never trust prose reports): run `"$HOME/work/loopkit/gate1-check.sh" <PR>` from the repo. It is report-only and checks ([references/gates-and-checks.md](./references/gates-and-checks.md)):
   - CI checks on the PR are green
   - `make test` passes locally (including `golden/` and `noqa-count.sh`)
   - Latest `usability-study/iter-*/summary.json` and `plan-audit/iter-*/summary.json` both report `blocker + major == 0`
   - Zero unresolved PR review threads
   - `# noqa` / `# type: ignore` count has not increased
2. Only if it passes, the bot **merges its own PR into `staging`** with `"$HOME/work/loopkit/bot-merge.sh" <PR>` (squash merge, bot identity only). Never push directly to `staging`, and never run `gh pr merge` yourself (the hook blocks both). `bot-merge.sh` uses `GH_BOT_TOKEN` (already in the agent's environment, exported by whoever launches the loop; never the human's personal login), refuses any base other than `staging`, and never prints the token. Agents never open `~/homeserver/secrets/` and never reference the token variable in a shell command. `GH_BOT_TOKEN` must be a **fine-grained** personal access token for the bot account: repository access limited to the app repos only, permissions limited to **Contents: write** and **Pull requests: write** (plus the read-only Metadata permission GitHub always adds), **no** Administration or other admin rights, and an expiry of **90 days or less**.
3. The merge triggers the `deploy-staging` workflow, which deploys Staging the same way production is deployed (runner into the `openclaw-ciaran` VM). Run `"$HOME/work/loopkit/staging-check.sh" --url https://homeserver.tail74994d.ts.net:928N/health --summary "<PR #, what changed, findings fixed>"`: it waits for that run, checks the health URL, and notifies the human through `notify.sh` with the staging link and the summary. If it fails it has already alerted the human: open a `needs-human` + `human:decision` issue (never touch the deployment), or treat an app bug as a finding for Phase 5.
4. **Circuit breaker:** After **3 failed Gate 1 cycles**, stop and open a `needs-human` + `human:decision` issue.
5. Write checkpoint `gate-1`.

### 8. Gates 2 + 3 (`staging` -> `main` PR = the human's approval)
1. Open the **`staging` -> `main` PR** (or update the one already open) linking every `summary.json` and report (`review`, `usability-study`, `plan-audit`, `human-feedback`) and the staging link, plus a `needs-human` + `human:merge` issue pointing to it. This PR is the human's approval; there is no separate staging-test issue or label.
2. The PR body tells the human: merge with **Create a merge commit** (never squash or rebase), and keep `staging` (never delete it). Comment `bug: <what is wrong>` to send it back.
3. Any `bug:` comment from the human on that PR reopens the fix loop: convert each one into `human-feedback/iter-N/findings.md` (`HUM-NNN`), run Phase 5, pass Gate 1 again with a new feature PR into `staging`, then post a short summary comment on the `staging` -> `main` PR (it picks up the new commits by itself).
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

Enforce these via `loopkit/protect-config.sh` in each engine's `PreToolUse` hook, declarative deny lists where an engine has them, the `loopkit/pre-push` lint gate, CI checks, and GitHub rulesets (verified read-only by `loopkit/check-repo-rules.sh`); see [references/lint-and-hooks.md](./references/lint-and-hooks.md). The guard is best-effort pattern matching: its **Residual risk** section lists what it cannot stop and the controls that cover those cases (rulesets, a token without `workflow` scope, Write-not-Admin access, root-owned `/srv/prod`).

---

## Reference Index
- [findings-format.md](./references/findings-format.md) — Findings schema, `summary.json`, iteration-2 tracking format, and `loop-state/<run-id>.json` checkpoint schema.
- [gates-and-checks.md](./references/gates-and-checks.md) — Repo prerequisites (`check-repo-rules.sh`), starting a run, production health (`check-live.sh`), Gate 1 (`gate1-check.sh`, `bot-merge.sh`, `staging-check.sh`), the `staging` -> `main` approval PR (Gates 2+3), GitHub labels, `needs-human.md` template, and `done_check` allowlist/denylist.
- [lint-and-hooks.md](./references/lint-and-hooks.md) — Ruff/mypy/duplicate-code config, lint levels (after each edit, end of turn, commit and push gate, `make test`), hook configs for both engines, `protect-config.sh` rules and residual risk, tests (`test-all.sh`), and gradual adoption.
- [review-roles.md](./references/review-roles.md) — Checklists, context boundaries, and JSON schemas for all 6 independent reviewer roles.
- [project-scaffold.md](./references/project-scaffold.md) — `Makefile`, `compose.staging.yaml`, `deploy-staging.yml` outline, `golden/` layout, and `tailscale serve` mapping.

---

## Future: sandboxing
Agents may later move into a VM or an engine's own sandbox. Nothing in this skill depends on that yet.
