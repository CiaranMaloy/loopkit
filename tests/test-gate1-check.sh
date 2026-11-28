#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $(MAKE) in fixture Makefiles
# Tests for gate1-check.sh with stub gh/make in a fixture repo. Proves it reports and never merges.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

G1="$LOOPKIT_DIR/gate1-check.sh"
R="$T/repo"
mkdir -p "$R/golden" "$R/.loop/runs/old" "$R/.loop/runs/run1" && cd "$R" || exit 1
git init -q -b claude/x .
printf 'lint:\n\ttrue\ntest:\n\ttrue\ncheck:\n\t$(MAKE) lint\n\t$(MAKE) test\n' >Makefile
printf '#!/usr/bin/env bash\nexit 0\n' >golden/run.sh && chmod +x golden/run.sh
echo 'x = 1' >a.py
git add -A && git -c user.name=t -c user.email=t@t commit -q -m init && git branch staging
printf '## FIX\n- REV-009 — stale\n## DEFER\n- none\n## DROP\n- none\n' >.loop/runs/old/triage.md
touch -d '2026-11-01' .loop/runs/old
printf '## FIX\n- none\n## DEFER\n- USR-004 — later\n## DROP\n- REV-002 — taste\n' >.loop/runs/run1/triage.md
unset GH_BOT_TOKEN GITHUB_BOT_TOKEN LOOP_HUMAN_LOGIN

stub make "echo \"make \$*\" >>\"$T/calls\"; exit \${STUB_MAKE_RC:-0}"
stub gh "echo \"gh \$*\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'pr view') echo \"{\\\"baseRefName\\\":\\\"\${STUB_BASE:-staging}\\\",\\\"headRefName\\\":\\\"claude/x\\\",\\\"state\\\":\\\"OPEN\\\"}\" ;;
  'pr checks') exit \${STUB_CHECKS_RC:-0} ;;
  'repo view') echo o/r ;;
  'api graphql') echo \${STUB_UNRESOLVED:-0} ;;
  'api user') echo \${STUB_LOGIN:-loop-bot} ;;
  'api repos/'*) echo \${STUB_ROLE:-write} ;;
  *) exit 0 ;;
esac"

echo "== everything green"
out="$(GH_BOT_TOKEN=github_pat_fake "$G1" 9)"; rc=$?
expect_rc 0 "$rc" "Gate 1 would pass"
expect_contains "$out" "Gate 1 would PASS" "pass summary"
expect_not_contains "$out" "FAIL" "no failures"

echo "== failures are all reported, nothing stops early"
printf '## FIX\n- REV-001 — wrong total (AC-002)\n- USR-002 — no keyboard Save (UX)\n## DEFER\n- none\n## DROP\n- none\n' >.loop/runs/run1/triage.md
out="$(STUB_MAKE_RC=2 STUB_CHECKS_RC=8 STUB_UNRESOLVED=3 STUB_BASE=main STUB_ROLE=admin "$G1" 9)"; rc=$?
expect_rc 1 "$rc" "Gate 1 would fail"
expect_contains "$out" "FAIL  PR targets staging" "wrong base reported"
expect_contains "$out" "checks still pending" "pending CI reported"
expect_contains "$out" "FAIL  make check passes" "make failure reported"
expect_contains "$out" "FIX=2" "open FIX items reported"
expect_contains "$out" "unresolved=3" "unresolved threads reported"
expect_contains "$out" "FAIL  bot identity can merge" "bot identity problem reported"

echo "== triage: run id argument, LOOP_RUN_ID, missing triage"
out="$(GH_BOT_TOKEN=x "$G1" 9 old)"
expect_contains "$out" "FIX=1" "explicit run id is used (old run has a FIX item)"
out="$(LOOP_RUN_ID=nosuch GH_BOT_TOKEN=x "$G1" 9)"; rc=$?
expect_rc 1 "$rc" "missing triage fails Gate 1"
expect_contains "$out" "run loopkit/review.sh --triage" "says how to make the triage"

echo "== the gate command is make check (lint then tests), not make test"
expect_contains "$(cat "$T/calls")" "make check" "gate1 runs make check"
expect_not_contains "$(cat "$T/calls")" "make test" "gate1 never runs make test"
printf '## FIX\n- none\n## DEFER\n- none\n## DROP\n- none\n' >.loop/runs/run1/triage.md
mv "$STUB/make" "$T/make.stub"   # real make: lint fails, tests pass
printf 'lint:\n\t@echo LINT-FAILED; false\ntest:\n\t@echo TESTS-PASSED\ncheck:\n\t$(MAKE) lint\n\t$(MAKE) test\n' >Makefile
out="$(GH_BOT_TOKEN=x "$G1" 9 run1)"; rc=$?
expect_rc 1 "$rc" "lint failure fails Gate 1 even though tests pass"
expect_contains "$out" "FAIL  make check passes" "make check failure reported"
expect_contains "$out" "LINT-FAILED" "shows the lint failure"
printf 'lint:\n\tfalse\ntest:\n\ttrue\n' >Makefile
out="$(GH_BOT_TOKEN=x "$G1" 9 run1)"
expect_contains "$out" "no 'check:' target" "a Makefile without check: is a FAIL"
mv "$T/make.stub" "$STUB/make"
git checkout -q Makefile

echo "== bot identity: ambient gh login is enough when it is the bot with Write"
out="$("$G1" 9 run1)"; rc=$?
expect_rc 0 "$rc" "Gate 1 passes without GH_BOT_TOKEN (ambient bot login)"
expect_contains "$out" "PASS  bot identity can merge" "bot identity passes"
out="$(LOOP_HUMAN_LOGIN=CiaranMaloy STUB_LOGIN=CiaranMaloy "$G1" 9 run1)"; rc=$?
expect_rc 1 "$rc" "human's own login fails Gate 1"

echo "== report only"
expect_not_contains "$(cat "$T/calls")" "pr merge" "never merges"
[ -z "$(git status --porcelain --untracked-files=no)" ] && ok "tracked files untouched" || bad "repo modified"
"$G1" >/dev/null 2>&1; expect_rc 2 $? "usage without PR number"

finish
