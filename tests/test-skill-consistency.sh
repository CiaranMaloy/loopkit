#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088  # literal $HOME, ~ and backticks are matched in the docs on purpose
# Checks the improvement-loop skill against what actually exists in loopkit and on the host:
# every loopkit script it names exists, labels match check-repo-rules.sh, ports follow the
# 808N/818N/828N + 908N/918N/928N scheme, no VM references, /srv layout, GH_BOT_TOKEN rules,
# the ~/.claude and ~/.gemini skill symlinks into loopkit/skill/, and the JSON templates are valid.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

SKILL="${SKILL_DIR:-$LOOPKIT_DIR/skill/improvement-loop}"
[ -f "$SKILL/SKILL.md" ] || skip_test "skill not found at $SKILL"
ALL="$(cat "$SKILL/SKILL.md" "$SKILL"/references/*.md)"

echo "== symlink"
for link in "$HOME/.claude/skills/improvement-loop" "$HOME/.gemini/config/skills/improvement-loop"; do
  [ -L "$link" ] && [ "$(readlink -f "$link")" = "$(readlink -f "$SKILL")" ] \
    && ok "$link is a symlink to the skill" || bad "$link is not a symlink to $SKILL"
done
[ -z "${SKILL_DIR:-}" ] && { git -C "$LOOPKIT_DIR" ls-files --error-unmatch skill/improvement-loop/SKILL.md >/dev/null 2>&1 \
  && ok "skill is tracked in loopkit git" || bad "skill/improvement-loop/SKILL.md is not tracked"; }

echo "== every loopkit file the skill names exists"
mapfile -t named < <(grep -oE 'loopkit/[A-Za-z0-9_./-]+' <<<"$ALL" | sed -E 's#^loopkit/##; s#[.,)`]+$##' | grep -E '\.(sh|template)$' | sort -u)
[ "${#named[@]}" -gt 5 ] && ok "skill names ${#named[@]} loopkit files" || bad "too few loopkit references found"
for f in "${named[@]}"; do
  if [ -e "$LOOPKIT_DIR/$f" ]; then ok "exists: loopkit/$f"; else bad "skill names missing file loopkit/$f"; fi
done

echo "== documented usage matches the scripts"
grep -q 'engine.sh <claude|agy> <profile> <prompt-file> \[high|fast\]' "$LOOPKIT_DIR/engine.sh" && ok "engine.sh signature" || bad "engine.sh signature drifted"
for o in --run --user-audit --triage --bugs-from; do grep -q -- "$o" "$LOOPKIT_DIR/review.sh" && ok "review.sh $o" || bad "review.sh $o missing"; done
grep -q -- '--wait' "$LOOPKIT_DIR/human-queue.sh" && ok "human-queue.sh --wait" || bad "human-queue.sh --wait missing"
for a in write read resume; do grep -qE "^  $a\)" "$LOOPKIT_DIR/checkpoint.sh" && ok "checkpoint.sh $a" || bad "checkpoint.sh $a missing"; done
for v in MAX_TURNS MAX_BUDGET_USD PRINT_TIMEOUT; do grep -q "$v" "$LOOPKIT_DIR/engine.sh" && ok "engine.sh honours $v" || bad "engine.sh ignores $v"; done

echo "== pipeline: plan, one review, one user audit, triage, fix, gates"
[ ! -e "$SKILL/references/review-roles.md" ] && ok "review-roles.md deleted" || bad "review-roles.md still present"
for w in senior-engineer design-engineer legal-compliance project-manager usability-study plan-audit synthetic summary.json spec.md DESIGN.md tasks.md loop-logs loop-state; do
  if grep -qF -- "$w" <<<"$ALL" || grep -qF -- "$w" "$LOOPKIT_DIR"/*.sh "$LOOPKIT_DIR/README.md"; then bad "removed concept still mentioned: $w"; else ok "gone: $w"; fi
done
headings="$(grep -E '^### [0-9]\. ' "$SKILL/SKILL.md" | sed -E 's/^### [0-9]\. //; s/ \(.*//')"
want=$'Plan\nBuild\nReview\nUser audit\nTriage\nFix\nGate 1\nGates 2 + 3'
[ "$headings" = "$want" ] && ok "SKILL.md phases: Plan, Build, Review, User audit, Triage, Fix, Gate 1, Gates 2 + 3" || bad "phases: $(tr '\n' ',' <<<"$headings")"
for f in plan.md review.md user-audit.md triage.md; do
  grep -qF "\`$f\`" "$SKILL/SKILL.md" && grep -qF "\`$f\`" "$SKILL/references/findings-format.md" && ok "run file $f documented" || bad "run file $f not documented"
done
grep -qF '`.loop/runs/<run-id>/` (gitignored), **at most 4 files**' "$SKILL/SKILL.md" && ok "4-file limit in .loop/runs/<run-id>/" || bad "4-file limit missing"
grep -qF '.loop/' "$SKILL/references/project-scaffold.md" && ok ".loop/ is gitignored by the scaffold" || bad ".gitignore .loop/ missing"
for l in FIX DEFER DROP; do
  grep -qF "**$l**" "$SKILL/SKILL.md" && grep -qF "\`$l\`" "$SKILL/references/findings-format.md" && grep -qE "^  $l +- " "$LOOPKIT_DIR/review.sh" \
    && ok "triage label $l in SKILL.md, findings-format.md and the review.sh prompt" || bad "triage label $l inconsistent"
done
grep -q 'one combined checklist' "$SKILL/SKILL.md" && grep -q 'Tests that would actually fail if the code were broken' "$LOOPKIT_DIR/review.sh" && ok "one combined review checklist" || bad "combined checklist missing"
grep -q 'Accept the AI-generated code as it is' "$SKILL/SKILL.md" && grep -q 'Accept the code as it is' "$LOOPKIT_DIR/review.sh" && ok "user audit accepts the code as it is" || bad "accept-as-is rule missing"
grep -q 'axe-core' "$LOOPKIT_DIR/review.sh" && grep -q 'top 10' "$SKILL/SKILL.md" && ok "user audit: Playwright + axe-core, top 10" || bad "user audit spec missing"
grep -q 'after \*\*2 iterations\*\*' "$SKILL/SKILL.md" && ok "fix loop: max 2 iterations" || bad "fix iteration limit missing"
grep -q 'One task per PR into `staging`' "$SKILL/SKILL.md" && ok "one task per PR into staging" || bad "one-task-per-PR rule missing"
grep -q 'last 3 runs' "$SKILL/SKILL.md" && grep -q 'LOOP_KEEP_RUNS:-3' "$LOOPKIT_DIR/prune.sh" && grep -q 'last 2 dated folders' "$SKILL/SKILL.md" && grep -q 'LOOP_KEEP_AUDITS:-2' "$LOOPKIT_DIR/prune.sh" \
  && ok "prune limits match (3 runs, 2 audit folders)" || bad "prune limits differ"
grep -qE '^check: test$' "$LOOPKIT_DIR/Makefile.template" && grep -qF 'any(. == "check")' "$LOOPKIT_DIR/check-repo-rules.sh" \
  && ! grep -qF 'any(. == "test")' "$LOOPKIT_DIR/check-repo-rules.sh" && grep -qF '`check` status check' "$SKILL/references/gates-and-checks.md" \
  && ok "required check is 'check' (make check) in template, check-repo-rules.sh and docs" || bad "required check name differs between template, check-repo-rules.sh and docs"

echo "== first-run alignment: make check, bot identity, user-audit container, golden size, no self-review"
if grep -nE '`make test`' "$SKILL/SKILL.md" "$SKILL/references/gates-and-checks.md" | grep -vE 'Never use `make test` alone' | grep -q .; then
  bad "SKILL.md/gates-and-checks.md still name make test as a gate: $(grep -nE '`make test`' "$SKILL/SKILL.md" "$SKILL/references/gates-and-checks.md" | grep -vE 'Never use' | head -n 2)"
else ok "SKILL.md and gates-and-checks.md gate on make check"; fi
for f in gate1-check.sh review.sh; do
  grep -qE 'make (test|"\$target")' "$LOOPKIT_DIR/$f" && ! grep -q 'make check' "$LOOPKIT_DIR/$f" && bad "$f still gates on make test" || ok "$f gates on make check"
done
for w in 'A classic token is accepted (a WARN, not a FAIL) only if the bot account has Write, not Admin' 'merges as the ambient `gh` login, but only after checking that it is not the human'; do
  grep -qF "$w" "$SKILL/SKILL.md" && grep -qF "$w" "$SKILL/references/gates-and-checks.md" && ok "token rule documented: ${w:0:40}..." || bad "token rule missing: $w"
done
grep -q 'warn "$label: fine-grained token"' "$LOOPKIT_DIR/check-repo-rules.sh" && grep -qF 'write|maintain) ;;' "$LOOPKIT_DIR/bot-merge.sh" \
  && ok "check-repo-rules WARNs on classic, bot-merge requires Write" || bad "token handling differs from the docs"
grep -qF 'mcr.microsoft.com/playwright/mcp' "$SKILL/SKILL.md" && grep -qF 'mcr\.microsoft\.com/playwright/mcp' "$LOOPKIT_DIR/protect-config.sh" && grep -qF 'mcr.microsoft.com/playwright/mcp' "$LOOPKIT_DIR/review.sh" \
  && ok "user-audit container image named in SKILL.md, guard and prompt" || bad "user-audit image inconsistent"
grep -qF 'install them instead of skipping this phase' "$SKILL/SKILL.md" && bad "missing Playwright still says open a needs-human issue" || ok "no needs-human issue just for missing host Playwright"
grep -qF '5–20 real cases, sized to the app' "$SKILL/SKILL.md" && grep -qF '5–20' "$SKILL/references/project-scaffold.md" && ! grep -qE '10[–-]20' <<<"$ALL" && ok "golden: 5-20 real cases, sized to the app" || bad "golden size not updated"
grep -q 'LOOP_AUTHOR_ENGINE' "$LOOPKIT_DIR/engine.sh" && grep -q 'LOOP_AUTHOR_ENGINE' "$LOOPKIT_DIR/review.sh" && grep -qF 'stops instead of falling back' "$SKILL/SKILL.md" && ok "engine.sh/review.sh enforce no self-review on fallback" || bad "no-self-review fallback rule missing"
grep -qF -- '--permission-mode auto' "$LOOPKIT_DIR/engine.sh" && grep -qF 'host is set up with `"$HOME/work/loopkit/install-host.sh"`' "$SKILL/SKILL.md" \
  && grep -qF 'still apply in auto mode' "$SKILL/SKILL.md" && ok "auto mode: engine flag, install-host.sh onboarding step, deny rules + hook still apply" || bad "auto-mode docs/flag missing"
grep -q 'prune.sh' "$LOOPKIT_DIR/engine.sh" && ok "engine.sh runs prune.sh" || bad "engine.sh does not prune"
grep -q 'triage.md' "$LOOPKIT_DIR/gate1-check.sh" && grep -q 'triage.md` has no FIX items' "$SKILL/SKILL.md" && ok "Gate 1 checks triage.md" || bad "Gate 1 triage check missing"
grep -q 'changelog.sh' "$SKILL/SKILL.md" && grep -q 'changelog.sh' "$SKILL/references/gates-and-checks.md" && ok "promotion PR carries changelog.sh output" || bad "changelog missing from promotion PR"
sk_phases="$(sed -nE 's/^After every phase.*Phases: (.*)\.$/\1/p' "$SKILL/SKILL.md" | tr -d '`' | tr -d ' ')"
ff_phases="$(sed -nE 's/^Phase names in order: (.*)$/\1/p' "$SKILL/references/findings-format.md" | sed -E 's/ \([^)]*\)//g' | tr -d '`.' | tr -d ' ')"
[ -n "$sk_phases" ] && [ "$sk_phases" = "$ff_phases" ] && ok "checkpoint phases agree ($sk_phases)" || bad "checkpoint phases differ: [$sk_phases] vs [$ff_phases]"

echo "== labels"
skill_labels="$(sed -nE 's/^\| `([a-z:-]+)` \|.*/\1/p' "$SKILL/references/gates-and-checks.md" | sort -u)"
script_labels="$(sed -nE 's/^LABELS=\((.*)\)$/\1/p' "$LOOPKIT_DIR/check-repo-rules.sh" | tr ' ' '\n' | sort -u)"
[ -n "$skill_labels" ] && [ "$skill_labels" = "$script_labels" ] && ok "label table matches check-repo-rules.sh ($(wc -l <<<"$skill_labels") labels)" \
  || bad "labels differ: skill=[$(tr '\n' ' ' <<<"$skill_labels")] script=[$(tr '\n' ' ' <<<"$script_labels")]"

echo "== ports"
bad_ports="$(grep -oE ':?[0-9]{3}[0-9N]\b' <<<"$ALL" | grep -E 'N$' | tr -d : | sort -u | grep -vxE '(808|818|828|908|918|928)N' || true)"
[ -z "$bad_ports" ] && ok "only 808N/818N/828N/908N/918N/928N used" || bad "unexpected ports: $bad_ports"
grep -q 'https=928N http://10.77.0.10:828N' <<<"$ALL" && ok "staging route 928N -> VM 10.77.0.10:828N (same path as production)" || bad "staging route example missing"
grep -q 'https=918N http://localhost:818N' <<<"$ALL" && ok "host preview route example" || bad "preview route example missing"
grep -qE 'https=908N[^|]*localhost' <<<"$ALL" && bad "skill re-points production 908N to localhost" || ok "production route 908N is never re-pointed"
grep -qE 'https=9081|https=9181' <<<"$ALL" && bad "skill has a command for an existing claw-hello route" || ok "no command touches existing 9081/9181 routes"

echo "== no VM, /srv layout, token rules"
grep -q '/home/cm/loopkit' <<<"$ALL" && bad "old VM loopkit path found" || ok "no old /home/cm/loopkit path"
grep -qiE 'incus exec|incus file' <<<"$ALL" && bad "skill tells agents to run incus" || ok "no incus commands for agents"
grep -q 'Existing production is never changed' "$SKILL/SKILL.md" && ok "rule: existing production never changed" || bad "existing-production rule missing"
grep -q '10.77.0.10:8081' "$SKILL/SKILL.md" && grep -q 'homeserver-deploy' "$SKILL/SKILL.md" && ok "claw-hello production location documented (VM, runner)" || bad "production location not documented"
grep -q 'check-live.sh" --phase <phase>-start' "$SKILL/SKILL.md" && grep -q -- '--phase <phase>-end' "$SKILL/SKILL.md" && ok "check-live at start and end of every phase" || bad "check-live phase rule missing"
grep -q 'check-live.sh" --phase setup-start' "$SKILL/SKILL.md" && ok "check-live in onboarding checklist" || bad "check-live missing from onboarding"
grep -q 'tailscale serve`, `incus`, `systemctl` or `docker compose` against production' "$SKILL/SKILL.md" && ok "hard rule: no prod infra commands" || bad "prod infra hard rule missing"
grep -qE 'runs-on: \[self-hosted, homeserver-deploy\]' "$SKILL/references/project-scaffold.md" && ok "staging deploys like production (homeserver-deploy runner)" || bad "staging outline does not use the production runner"
grep -q 'container_name: claw-hello-staging' "$SKILL/references/project-scaffold.md" && grep -q 'image: claw-hello:staging' "$SKILL/references/project-scaffold.md" \
  && ok "staging override has its own container name and image tag" || bad "staging override could collide with production"
grep -q 'staging-check.sh" --url https://homeserver.tail74994d.ts.net:928N/health' "$SKILL/SKILL.md" && ok "Gate 1 runs staging-check.sh on 928N/health" || bad "staging-check.sh missing from Gate 1"
grep -q 'merges its own PR into `staging`' "$SKILL/SKILL.md" && ok "Gate 1: bot merges its own PR into staging" || bad "bot merge rule missing"
grep -q 'Create a merge commit' "$SKILL/SKILL.md" && grep -q 'Create a merge commit' "$SKILL/references/gates-and-checks.md" && ok "staging -> main uses a merge commit" || bad "merge-commit rule missing"
grep -q 'never delete it' "$SKILL/SKILL.md" && grep -q 'Do \*\*not\*\* delete `staging`' "$SKILL/references/gates-and-checks.md" && ok "staging is never deleted" || bad "keep-staging rule missing"
grep -q 'The bot never merges into `main`' "$SKILL/SKILL.md" && ok "bot never merges into main" || bad "main merge rule missing"
grep -q 'bug:' "$SKILL/SKILL.md" && grep -q 'reopens the fix loop' "$SKILL/SKILL.md" && ok "bug: comment on the PR reopens the fix loop" || bad "bug: rule missing"
grep -q 'Gate 2 (Human Staging Test)' "$SKILL/SKILL.md" && bad "separate Gate 2 still present" || ok "Gates 2 and 3 combined into the staging -> main PR"
grep -qx 'https://homeserver.tail74994d.ts.net:9081/ claw-hello' "$LOOPKIT_DIR/live-urls.conf" && ok "live-urls.conf watches claw-hello :9081" || bad "live-urls.conf"
grep -qE 'localhost:808N' <<<"$ALL" && bad "production assumed on host (localhost:808N)" || ok "no localhost:808N production checks"
grep -q '/srv/prod/<app>/data' <<<"$ALL" && ok "/srv/prod/<app>/data reserved for host production" || bad "/srv/prod convention missing"
grep -q '/srv/apps/<app>-staging/data' <<<"$ALL" && ok "staging data in /srv/apps/<app>-staging/data" || bad "staging convention missing"
grep -q '/srv/apps/<app>/data' <<<"$ALL" && bad "old /srv/apps/<app>/data production path still present" || ok "no old production path"
for w in 'fine-grained' 'Contents: write' 'Pull requests: write' '90 days or less' 'no\*\* Administration'; do
  grep -qE "$w" "$SKILL/SKILL.md" && grep -qE "$w" "$SKILL/references/gates-and-checks.md" && ok "GH_BOT_TOKEN rule: $w" || bad "GH_BOT_TOKEN rule missing: $w"
done
grep -q 'Future: sandboxing' "$SKILL/SKILL.md" && ok "sandboxing note present" || bad "sandboxing note missing"
grep -qF "The agent guard is a speed bump; required CI checks are the gate." "$SKILL/SKILL.md" && ok "guard is a speed bump, CI is the gate" || bad "speed-bump sentence missing"
grep -qE "^## 4\. Standard GitHub Labels" "$SKILL/references/gates-and-checks.md" && bad "gates-and-checks.md heading numbers skip 3" || ok "gates-and-checks.md headings are numbered in order"
grep -q 'jscpd --' <<<"$ALL" && bad "jscpd still used as a tool" || ok "jscpd dropped"

echo "== audit 2026-11-27: toolkit list, VM name, phases, tool-agnostic SKILL.md, lint gate, residual risk"
toolkit="$(grep -m1 'lives only at `$HOME/work/loopkit/`' "$SKILL/SKILL.md")"
for f in $(sed -nE '/^SCRIPTS=\(/,/\)$/p; /^TEMPLATES=\(/p' "$LOOPKIT_DIR/test-all.sh" | tr -d '()' | sed -E 's/^(SCRIPTS|TEMPLATES)=//' | tr ' ' '\n' | grep -E '\.(sh|template)$|^pre-push$') live-urls.conf; do
  grep -qF "\`$f\`" <<<"$toolkit" && ok "SKILL.md toolkit list names $f" || bad "SKILL.md toolkit list misses $f"
done
grep -qE '(the|into the|in the) `agents` (Incus )?VM|agents VM' <<<"$ALL" && bad "10.77.0.10 called the agents VM" || ok "no doc calls 10.77.0.10 the agents VM"
grep -q '`openclaw-ciaran` Incus VM (`10.77.0.10`)' "$SKILL/SKILL.md" && ok "production VM named openclaw-ciaran (10.77.0.10)" || bad "openclaw-ciaran not named"
grep -qE 'agents VM' "$LOOPKIT_DIR/protect-config.sh" "$LOOPKIT_DIR/README.md" && bad "loopkit still says agents VM" || ok "loopkit names the VMs correctly"
phases="$(grep -oE '`gate-[0-9](-[0-9])?`' <<<"$ALL" | sort -u | tr -d '`' | tr '\n' ' ')"
[ "$phases" = "gate-1 gate-2-3 " ] && ok "gate phases are gate-1 and gate-2-3 only" || bad "gate phases: $phases"
grep -q '`release`' "$SKILL/references/findings-format.md" && grep -q 'checkpoint `release`' "$SKILL/SKILL.md" && ok "post-merge phase is release" || bad "release phase missing"
grep -qE '\.claude/|Claude Code sandbox|^claude "' "$SKILL/SKILL.md" && bad "SKILL.md has single-engine instructions" || ok "SKILL.md is engine-agnostic"
grep -q 'agy "Use the improvement-loop skill' "$SKILL/references/gates-and-checks.md" && ok "run can be started from either engine" || bad "agy launcher missing"
grep -q 'install-git-hooks.sh' "$SKILL/SKILL.md" && grep -q 'uv tool install pre-commit' "$SKILL/SKILL.md" && ok "onboarding installs the lint gate and pre-commit" || bad "lint gate missing from onboarding"
grep -q 'pre-push hook' "$SKILL/SKILL.md" && grep -q -- '--no-verify' "$SKILL/SKILL.md" && ok "push gate and its bypasses documented" || bad "push gate rule missing"
grep -q 'npx playwright --version' "$SKILL/SKILL.md" && ok "Phase 4 says Playwright/axe-core must be installed (needs-human otherwise)" || bad "Playwright prerequisite missing"
grep -q '### Residual risk' "$SKILL/references/lint-and-hooks.md" && ok "residual risk section present" || bad "residual risk section missing"
for w in 'GitHub rulesets plus CODEOWNERS' 'no `workflow` scope' 'Write, not Admin' 'root-owned' 'Only `GH_BOT_TOKEN` is in the agent'"'"'s environment'; do
  grep -qF "$w" "$SKILL/references/lint-and-hooks.md" && ok "residual risk names control: $w" || bad "residual risk misses: $w"
done
# The known open bypasses are listed, so a re-audit can treat them as accepted risk.
RR="$(sed -n '/^### Residual risk/,/^## /p' "$SKILL/references/lint-and-hooks.md")"
for w in 'python -c' 'awk ENVIRON' 'docker --context' 'tailscale --socket' 'Variable splicing'; do
  grep -qF "$w" <<<"$RR" && ok "residual risk lists bypass: $w" || bad "residual risk misses bypass: $w"
done
# AUD-011: Semgrep runs one fixed, named ruleset everywhere; never --config auto.
if grep -rqE -- 'semgrep( scan)? [^`]*--config[ =]auto' "$SKILL" "$LOOPKIT_DIR"/*.sh "$LOOPKIT_DIR"/*.template; then
  bad "semgrep --config auto is still mentioned"
else
  ok "no semgrep --config auto anywhere"
fi

echo "== templates"
n=0
while IFS= read -r -d '' block; do
  n=$((n + 1))
  jq -e . >/dev/null 2>&1 <<<"$block" && ok "JSON template $n is valid" || bad "JSON template $n invalid"
done < <(awk '/^```json$/{f=1; b=""; next} /^```$/{if(f){printf "%s%c", b, 0}; f=0; next} f{b=b $0 "\n"}' "$SKILL/references/lint-and-hooks.md")
[ "$n" -eq 2 ] && ok "two hook templates (agy + Claude Code)" || bad "expected 2 JSON templates, found $n"
grep -q '"command": "$HOME/work/loopkit/protect-config.sh"' "$SKILL/references/lint-and-hooks.md" && ok "templates use \$HOME/work/loopkit" || bad "template hook paths"
diff <(sed -n '/^```makefile$/,/^```$/p' "$SKILL/references/project-scaffold.md" | sed '1d;$d') "$LOOPKIT_DIR/Makefile.template" >/dev/null \
  && ok "project-scaffold.md Makefile matches Makefile.template" || bad "project-scaffold.md Makefile differs from Makefile.template"

finish
