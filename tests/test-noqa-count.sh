#!/usr/bin/env bash
# Tests for noqa-count.sh: suppression count may not increase over staging or .noqa-baseline.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

N="$LOOPKIT_DIR/noqa-count.sh"
R="$T/repo"
mkdir -p "$R" && cd "$R" || exit 1
git init -q -b main .
gc() { git -c user.name=t -c user.email=t@t commit -q -m "$1"; }
printf 'import os  # noqa: F401\nx = 1  # type: ignore\n' >a.py
git add a.py && gc base && git branch staging

out="$("$N")"; rc=$?
expect_rc 0 "$rc" "same count as staging passes"
expect_contains "$out" "current=2, baseline=2" "counts reported"

printf 'y = 2  # noqa\n' >>a.py
out="$("$N" 2>&1)"; rc=$?
expect_rc 1 "$rc" "added suppression fails"
expect_contains "$out" "increased by 1" "increase reported"

printf 'z = 3  # type:ignore[attr]\n' >b.py
"$N" >/dev/null 2>&1; expect_rc 1 $? "untracked new file counted"
rm b.py

git checkout -q a.py
sed -i 's/  # type: ignore//' a.py
"$N" >/dev/null 2>&1; expect_rc 0 $? "removing a suppression passes"

"$N" main >/dev/null 2>&1; expect_rc 0 $? "explicit base ref accepted"

echo "== outside git: .noqa-baseline"
P="$T/plain"; mkdir -p "$P" && cd "$P" || exit 1
printf 'a = 1  # noqa\nb = 2  # noqa\n' >m.py
echo 1 >.noqa-baseline
"$N" >/dev/null 2>&1; expect_rc 1 $? "above baseline file fails"
echo 2 >.noqa-baseline
"$N" >/dev/null 2>&1; expect_rc 0 $? "at baseline file passes"

finish
