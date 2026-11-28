# Gates, Labels, Templates & `done_check` Rules

> Every gate check must be verified by running commands and inspecting exit codes—never by trusting narrative summaries.

---

## 0. Repo prerequisites and starting a run

### Repo prerequisites (read-only check)
```bash
"$HOME/work/loopkit/check-repo-rules.sh" <owner/repo>
```
Uses only read-only `gh api` calls and reports PASS/FAIL for: `main` and `staging` exist; the `protect-main` ruleset (PR required, 1 approval, code-owner review, conversation resolution, `check` status check, force pushes and deletions blocked, admin bypass); the `protect-staging` ruleset (PR required, 0 approvals, `check` status check, up-to-date branches, force pushes and deletions blocked, empty bypass list); a `check` check has reported on `main` (the CI job named `check`, which runs `make check`); `CODEOWNERS` covers `.github/`, `.claude/`, `.agents/`, `pyproject.toml` and `Makefile`; "Automatically delete head branches" is off, merge commits and squash merges are allowed (repo and rulesets), `protect-staging` restricts deletions; all labels in Section 3 exist; and the bot identity (Write, not Admin) (ambient `gh` login and `GH_BOT_TOKEN`: not the human, write not admin, fine-grained, expires within 90 days). Ruleset bypass lists are only visible to repo admins, so run it as the human to verify those two lines. It never changes anything; fix FAILs on github.com.

### Starting a run
The human starts the agent from the repo checkout with the bot token in the environment (the agent never reads it from disk):
```bash
cd ~/work/<repo>
export GH_BOT_TOKEN="<bot token>"   # optional: human pastes or loads it; agents never do. Without it,
                                    # bot-merge.sh uses the ambient gh login (must be the bot, Write not Admin)
claude "Use the improvement-loop skill on this repo. Run ID: <repo>-001. Start at Phase 1 (Plan)."
# or, to lead with agy:
agy "Use the improvement-loop skill on this repo. Run ID: <repo>-001. Start at Phase 1 (Plan)."
```
The other engine takes part through `loopkit/engine.sh` and `loopkit/review.sh` (review, user audit, triage) as the opposite engine.

### Production health (every phase and every setup task)
```bash
"$HOME/work/loopkit/check-live.sh" --phase <phase>-start   # before the phase
"$HOME/work/loopkit/check-live.sh" --phase <phase>-end     # after it, before the checkpoint
```
Curls every URL in `$HOME/work/loopkit/live-urls.conf` (human-edited; first entry `https://homeserver.tail74994d.ts.net:9081/` for `claw-hello`) and exits `1` if any is down, after alerting the human through `notify.sh`. On failure: stop and open a `needs-human` + `human:decision` issue. Existing deployments, runners and `tailscale serve` routes are never changed by the loop or during setup.

## 1. Gate 1: Automated -> Staging

Run from the repo checkout. It is **report-only** (never merges, never edits) and runs every check even when an earlier one fails:

```bash
"$HOME/work/loopkit/gate1-check.sh" <PR> [<run-id>]   # run id default: LOOP_RUN_ID, else the newest .loop/runs folder
```

It checks, in order:
1. The PR targets `staging` and is open
2. CI checks on the PR are green (`gh pr checks`)
3. `make check` passes (the one gate command and required CI check: lint, then the tests; see `Makefile.template`). A Makefile without a `check:` target fails
4. `noqa-count.sh staging`: `# noqa` / `# type: ignore` count has not increased
5. `golden.sh golden`: golden cases pass
6. The run's `.loop/runs/<run-id>/triage.md` exists and its `## FIX` section has no items (DEFER and DROP do not block)
7. Zero unresolved PR review threads (GraphQL)
8. The merge identity passes `bot-merge.sh --dry-run` (`GH_BOT_TOKEN`, else the ambient `gh` login: not the human, Write not Admin)

Exit code `0` means Gate 1 would pass.

### Squash-merge to `staging` using Bot Identity (NEVER personal login)
Only after `gate1-check.sh` passes:

```bash
"$HOME/work/loopkit/bot-merge.sh" <PR>
```

`bot-merge.sh` is the only script that uses the bot token. It reads `GH_BOT_TOKEN` (or `GITHUB_BOT_TOKEN`) from the environment, exported by whoever launches the loop, and never prints it. **Token rules** (checked by `loopkit/check-repo-rules.sh`): a **fine-grained** personal access token for the bot account is preferred: repository access limited to the app repos only, permissions limited to **Contents: write** and **Pull requests: write** (plus the read-only Metadata permission GitHub always adds), **no** Administration or other admin rights, and an expiry of **90 days or less**. A classic token is accepted (a WARN, not a FAIL) only if the bot account has Write, not Admin, on the repo and the token expires in 90 days or less; Admin rights or no expiry are a FAIL. If `GH_BOT_TOKEN` is not exported, `bot-merge.sh` merges as the ambient `gh` login, but only after checking that it is not the human (`CiaranMaloy`, or `LOOP_HUMAN_LOGIN`) and has Write, not Admin; otherwise it refuses (exit 4). It refuses PRs whose base is not `staging`, PRs that are not open, and identities that belong to the human or have Admin (exit `4`). If no identity works (token rejected, `gh` not logged in) it exits `3`: stop and open a `needs-human` + `human:secret` issue. Agents never open `~/homeserver/secrets/` or any `*.env` file, and never reference the token variables in shell commands (the `PreToolUse` hook blocks it).

### Deploy Staging, check it, notify the human
The squash merge into `staging` triggers the human-owned `deploy-staging` workflow, which deploys Staging the same way production is deployed (the `homeserver-deploy` runner into the `openclaw-ciaran` VM, project `<app>-staging`, port `828N`). Then:

```bash
# Replace N with the project slot (1 = claw-hello -> https://homeserver.tail74994d.ts.net:9281/)
"$HOME/work/loopkit/staging-check.sh" \
  --url "https://homeserver.tail74994d.ts.net:928N/health" \
  --summary "PR #${PR_NUM}: <one line on what changed and which findings it fixes>"
"$HOME/work/loopkit/check-live.sh" --phase gate-1   # production must still be up
```

`staging-check.sh` waits for the latest `deploy-staging` run on `staging` (fails if the run fails), retries the health URL until it answers `2xx`, and notifies the human through `notify.sh` with the staging link and the summary (or with the failure). It never deploys or changes anything.

**Circuit breaker:** Track consecutive failed Gate 1 attempts in `.loop/state/<run-id>.json`. After **3 failed cycles**, halt and open a `needs-human` + `human:decision` issue.

---

## 2. Gates 2 + 3: the `staging` -> `main` PR (human approval and merge)

The human approves by merging this PR. There is no separate staging-test issue or `staging-approved` label.

```bash
# 1. Open the staging -> main promotion PR, or reuse the open one (agents NEVER merge it)
"$HOME/work/loopkit/changelog.sh" >changelog.md   # one line per squash-merged PR since the last promotion
PR_MAIN="$(gh pr list --base main --head staging --state open --json number --jq '.[0].number')"
if [ -z "$PR_MAIN" ]; then
  gh pr create --base main --head staging \
    --title "Promote staging to production" \
    --body-file release-pr.md
fi

# 2. Open the human:merge issue pointing at it
gh issue create --label "needs-human,human:merge" \
  --title "Review and merge staging -> main" \
  --body-file needs-human.md
```

`release-pr.md` (a temporary file, never committed) must contain: the staging link (`https://homeserver.tail74994d.ts.net:928N/`), the output of `changelog.sh` (`changelog.md`; each line names its PR, whose body carries its triage block), and these instructions for the human:
- Merge with **Create a merge commit**. Never squash or rebase `staging` -> `main`.
- Do **not** delete `staging` after merging.
- Comment `bug: <what is wrong>` on this PR to send it back to the fix loop.

**`bug:` comments reopen the fix loop.** Poll the PR's comments by the human (`gh pr view "$PR_MAIN" --json comments`). On a new feature PR into `staging`, run `loopkit/review.sh --triage --bugs-from "$PR_MAIN" --run <run-id> <PR>` (every `bug:` comment becomes a FIX item, `HUM-NNN`), run the fix phase, pass Gate 1 again, then comment a short summary on the promotion PR and refresh its changelog (`gh pr edit "$PR_MAIN" --body-file release-pr.md`).

**After the human merges** (`gh pr view "$PR_MAIN" --json state` is `MERGED`), the existing deploy workflow deploys production; the loop never deploys, restarts or re-routes it:

```bash
"$HOME/work/loopkit/check-live.sh" --phase release   # alerts the human via notify.sh on failure
"$HOME/work/loopkit/notify.sh" "[release] ${REPO} merged to main; production health OK."
docker compose -p "<app>-preview" down            # only a host preview the loop created; never production
```

---

## 3. Standard GitHub Labels

Create these labels in every project repo using the loop:

| Label | Purpose |
|---|---|
| `needs-human` | Base label polled by `loopkit/human-queue.sh` |
| `human:decision` | Plan approval, ambiguous spec, 3x Gate 1 circuit breaker, production down, or anything touching production / runners / `tailscale serve` / `incus` / `systemctl` |
| `human:secret` | Missing credential/API key the human must provision |
| `human:account` | External account creation, OAuth login, or billing setup |
| `human:test` | Optional: ask the human to test something specific on Staging (`:928N`) |
| `human:merge` | The `staging` -> `main` approval PR (Gates 2 + 3); human merges with a merge commit |
| `approved` | Human sign-off on the plan PR, unlocking Phase 2 (Build) |

---

## 4. `needs-human.md` Issue Template

Place at `.github/ISSUE_TEMPLATE/needs-human.md` (created by human/scaffold, never modified by agents):

```markdown
---
name: Needs Human
about: Action required from Ciaran to unblock the improvement loop
labels: needs-human
---

## What is needed
<!-- Concise description of the decision, secret, test, or merge needed -->

## Context
- Branch / PR:
- Staging / Preview URL:
- Related files or summaries:

## Automated completion check
done_check: gh issue view <NUMBER> --json labels --jq .labels[].name
```

---

## 5. `done_check` Allowlist & Denylist (`loopkit/human-queue.sh`)

`human-queue.sh` parses `done_check:` without shell evaluation (`read -r -a` + `timeout 30s "${cmd_args[@]}"`).

### Allowed Read-Only Prefixes
- `gh pr (view|list|checks|status|diff) ...`
- `gh issue (view|list|status) ...`
- `gh run (view|list) ...`
- `gh repo view ...`
- `gh release (view|list) ...`
- `gh api <endpoint>` (GET only — no `-X`/`--method`/`-f`/`-F`/`--field`/`--raw-field`/`--input`)
- `grep ...`
- `test ...`
- `curl -fsS ...` (GET only — no `-X`/`-d`/`-F`/`-T`/`-o`/`-O`)

### Always Rejected (Denylist)
- Shell metacharacters: `;`, `|`, `&`, `<`, `>`, `` ` ``, `(`, `)`, `{`, `}`, `$(`, `${`, newlines
- Mutating / wrapper commands: `rm`, `sudo`, `su`, `chmod`, `chown`, `mv`, `cp`, `dd`, `mkfs`, `kill`, `pkill`, `reboot`, `shutdown`, `eval`, `exec`, `source`, `bash`, `sh`, `zsh`, `dash`, `python`, `python3`, `perl`, `ruby`, `node`, `nc`, `netcat`, `ssh`, `scp`, `rsync`, `tee`, `sed`, `awk`
- Write flags on `curl` / `gh` (case-sensitive, so `test -f` / `test -d` stay valid): `-X`, `--request`, `-d`, `--data*`, `-f`, `--field`, `--raw-field`, `-F`, `--form`, `--input`, `-T`, `--upload-file`, `-o`, `--output`, `-O`, `--remote-name`, `--method`
- Sensitive paths anywhere in the check: `homeserver/secrets`, `.ssh`, `.config/gh`, `*.env`, `/srv/prod`
