#!/usr/bin/env bash
# Tests for golden.sh: missing dir, run.sh, pytest cases, GOLDEN_RUNNER.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

G="$LOOPKIT_DIR/golden.sh"
cd "$T" || exit 1

"$G" >/dev/null 2>&1; expect_rc 1 $? "missing golden/ fails"

mkdir -p golden
"$G" >/dev/null 2>&1; expect_rc 1 $? "empty golden/ fails"

printf '#!/usr/bin/env bash\nexit 0\n' >golden/run.sh; chmod +x golden/run.sh
"$G" >/dev/null 2>&1; expect_rc 0 $? "passing run.sh passes"
printf '#!/usr/bin/env bash\nexit 4\n' >golden/run.sh
"$G" >/dev/null 2>&1; expect_rc 4 $? "failing run.sh propagates exit code"
rm golden/run.sh

printf 'def test_case_01():\n    assert 2 + 2 == 4\n' >golden/test_golden.py
"$G" >/dev/null 2>&1; expect_rc 0 $? "passing pytest golden case"
printf 'def test_case_01():\n    assert 2 + 2 == 5\n' >golden/test_golden.py
"$G" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "failing golden case fails (exit $rc)" || bad "failing case passed"
rm golden/test_golden.py

mkdir -p custom && echo ok >custom/case.txt
GOLDEN_RUNNER="test -f" "$G" custom >/dev/null 2>&1; rc=$?
# test -f on a directory is false: proves the runner received the dir argument.
expect_rc 1 "$rc" "GOLDEN_RUNNER invoked with golden dir"
GOLDEN_RUNNER="test -d" "$G" custom >/dev/null 2>&1; expect_rc 0 $? "GOLDEN_RUNNER success"

finish
