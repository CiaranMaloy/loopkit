#!/usr/bin/env bash
# Tests for gate1-check.sh with stub gh/make in a fixture repo. Proves it reports and never merges.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

G1="$LOOPKIT_DIR/gate1-check.sh"
R="$T/repo"
mkdir -p "$R/golden" "$R/.loop/runs/old" "$R/.loop/runs/run1" && cd "$R" || exit 1
git init -q -b claude/x .
printf 'test:\n\ttrue\n' >Makefile
printf '#!/usr/bin/env bash\nexit 0\n' >golden/run.sh && chmod +x golden/run.sh
echo 'x = 1' >a.py
git add -A && git -c user.name=t -c user.email=t@t commit -q -m init && git branch staging
printf '## FIX\n- REV-009 — stale\n## DEFER\n- none\n## DROP\n- none\n' >.loop/runs/old/triage.md
touch -d '2026-11-01' .loop/runs/old
printf '## FIX\n- none\n## DEFER\n- USR-004 — later\n## DROP\n- REV-002 — taste\n' >.loop/runs/run1/triage.md
unset GH_BOT_TOKEN GITHUB_BOT_TOKEN

stub make "echo \"make \$*\" >>\"$T/calls\"; exit \${STUB_MAKE_RC:-0}"
stub gh "echo \"gh \$*\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'pr view') echo \"{\\\"baseRefName\\\":\\\"\${STUB_BASE:-staging}\\\",\\\"headRefName\\\":\\\"claude/x\\\",\\\"state\\\":\\\"OPEN\\\"}\" ;;
  'pr checks') exit \${STUB_CHECKS_RC:-0} ;;
  'repo view') echo o/r ;;
  'api graphql') echo \${STUB_UNRESOLVED:-0} ;;
  *) exit 0 ;;
esac"

echo "== everything green"
out="$(GH_BOT_TOKEN=github_pat_fake "$G1" 9)"; rc=$?
expect_rc 0 "$rc" "Gate 1 would pass"
expect_contains "$out" "Gate 1 would PASS" "pass summary"
expect_not_contains "$out" "FAIL" "no failures"

echo "== failures are all reported, nothing stops early"
printf '## FIX\n- REV-001 — wrong total (AC-002)\n- USR-002 — no keyboard Save (UX)\n## DEFER\n- none\n## DROP\n- none\n' >.loop/runs/run1/triage.md
out="$(STUB_MAKE_RC=2 STUB_CHECKS_RC=8 STUB_UNRESOLVED=3 STUB_BASE=main "$G1" 9)"; rc=$?
expect_rc 1 "$rc" "Gate 1 would fail"
expect_contains "$out" "FAIL  PR targets staging" "wrong base reported"
expect_contains "$out" "checks still pending" "pending CI reported"
expect_contains "$out" "FAIL  make test passes" "make failure reported"
expect_contains "$out" "FIX=2" "open FIX items reported"
expect_contains "$out" "unresolved=3" "unresolved threads reported"
expect_contains "$out" "GH_BOT_TOKEN not set" "missing bot token reported"

echo "== triage: run id argument, LOOP_RUN_ID, missing triage"
out="$(GH_BOT_TOKEN=x "$G1" 9 old)"
expect_contains "$out" "FIX=1" "explicit run id is used (old run has a FIX item)"
out="$(LOOP_RUN_ID=nosuch GH_BOT_TOKEN=x "$G1" 9)"; rc=$?
expect_rc 1 "$rc" "missing triage fails Gate 1"
expect_contains "$out" "run loopkit/review.sh --triage" "says how to make the triage"

echo "== report only"
expect_not_contains "$(cat "$T/calls")" "pr merge" "never merges"
[ -z "$(git status --porcelain --untracked-files=no)" ] && ok "tracked files untouched" || bad "repo modified"
"$G1" >/dev/null 2>&1; expect_rc 2 $? "usage without PR number"

finish
