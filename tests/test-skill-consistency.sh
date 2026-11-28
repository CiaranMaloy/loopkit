#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088  # literal $HOME, ~ and backticks are matched in the docs on purpose
# Checks the improvement-loop skill against what actually exists in loopkit and on the host:
# every loopkit script it names exists, labels match check-repo-rules.sh, ports follow the
# 808N/818N/828N + 908N/918N/928N scheme, no VM references, /srv layout, GH_BOT_TOKEN rules,
# the ~/.claude/skills symlink, and the JSON templates are valid.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

SKILL="${SKILL_DIR:-$HOME/.gemini/config/skills/improvement-loop}"
[ -f "$SKILL/SKILL.md" ] || skip_test "skill not found at $SKILL"
ALL="$(cat "$SKILL/SKILL.md" "$SKILL"/references/*.md)"

echo "== symlink"
[ "$(readlink -f "$HOME/.claude/skills/improvement-loop")" = "$(readlink -f "$SKILL")" ] \
  && ok "~/.claude/skills/improvement-loop resolves to the skill" || bad "symlink does not resolve to $SKILL"

echo "== every loopkit file the skill names exists"
mapfile -t named < <(grep -oE 'loopkit/[A-Za-z0-9_./-]+' <<<"$ALL" | sed -E 's#^loopkit/##; s#[.,)`]+$##' | grep -E '\.(sh|template)$' | sort -u)
[ "${#named[@]}" -gt 5 ] && ok "skill names ${#named[@]} loopkit files" || bad "too few loopkit references found"
for f in "${named[@]}"; do
  if [ -e "$LOOPKIT_DIR/$f" ]; then ok "exists: loopkit/$f"; else bad "skill names missing file loopkit/$f"; fi
done

echo "== documented usage matches the scripts"
grep -q 'engine.sh <claude|agy> <profile> <prompt-file> \[high|fast\]' "$LOOPKIT_DIR/engine.sh" && ok "engine.sh signature" || bad "engine.sh signature drifted"
grep -q -- '--role <role>' "$LOOPKIT_DIR/review.sh" && ok "review.sh --role" || bad "review.sh --role missing"
grep -q -- '--wait' "$LOOPKIT_DIR/human-queue.sh" && ok "human-queue.sh --wait" || bad "human-queue.sh --wait missing"
for a in write read resume; do grep -qE "^  $a\)" "$LOOPKIT_DIR/checkpoint.sh" && ok "checkpoint.sh $a" || bad "checkpoint.sh $a missing"; done
for v in MAX_TURNS MAX_BUDGET_USD PRINT_TIMEOUT; do grep -q "$v" "$LOOPKIT_DIR/engine.sh" && ok "engine.sh honours $v" || bad "engine.sh ignores $v"; done
for r in senior-engineer security project-manager ux design-engineer legal-compliance; do
  grep -qE "^## .*\(\`$r\`\)" "$SKILL/references/review-roles.md" && grep -q "$r" "$LOOPKIT_DIR/review.sh" \
    && ok "review role $r documented and supported" || bad "review role $r mismatch"
done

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
SG="$(sed -nE 's/^SEMGREP_CONFIG \?= (.*)$/\1/p' "$LOOPKIT_DIR/Makefile.template")"
[ -n "$SG" ] && grep -qF "default \`$SG\`" "$SKILL/references/review-roles.md" \
  && ok "review-roles names the Makefile's semgrep ruleset ($SG)" || bad "review-roles does not name the Makefile ruleset '$SG'"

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
