#!/usr/bin/env bash
# Tests for checkpoint.sh write/read/resume in a temporary git repo.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

CP="$LOOPKIT_DIR/checkpoint.sh"
cd "$T" || exit 1
git init -q -b claude/feature . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init

"$CP" >/dev/null 2>&1; expect_rc 2 $? "no args -> usage"
"$CP" write 'bad id!' review 1 >/dev/null 2>&1; expect_rc 2 $? "invalid run-id rejected"
"$CP" write run1 review x >/dev/null 2>&1; expect_rc 2 $? "non-integer iteration rejected"
"$CP" read nope >/dev/null 2>&1; expect_rc 1 $? "read of missing checkpoint fails"

out="$("$CP" write run1 review 2 usability-study/iter-2/summary.json plan-audit/iter-2/summary.json)"; rc=$?
expect_rc 0 "$rc" "write ok"
expect_contains "$out" ".loop/state/run1.json" "prints state file path"
j="$("$CP" read run1)"
[ "$(jq -r .phase <<<"$j")" = review ] && ok "phase stored" || bad "phase"
[ "$(jq -r .iteration <<<"$j")" = 2 ] && ok "iteration stored as number" || bad "iteration"
[ "$(jq -r .branch <<<"$j")" = claude/feature ] && ok "branch stored" || bad "branch"
[ "$(jq -r '.summaries | length' <<<"$j")" = 2 ] && ok "summaries stored" || bad "summaries"
[ "$(jq -r .last_commit <<<"$j")" = "$(git rev-parse --short HEAD)" ] && ok "commit stored" || bad "commit"

"$CP" write run1 fix-loop 3 >/dev/null
r="$("$CP" resume run1)"
expect_contains "$r" "fix-loop" "resume shows latest phase"
expect_contains "$r" "3" "resume shows latest iteration"
[ -z "$(find .loop/state -name '.run1.*')" ] && ok "no temp files left behind" || bad "temp files left"

LOOP_STATE_DIR="$T/elsewhere" "$CP" write run2 build 1 >/dev/null
[ -f "$T/elsewhere/run2.json" ] && ok "LOOP_STATE_DIR respected" || bad "LOOP_STATE_DIR ignored"

finish
