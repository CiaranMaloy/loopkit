#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $(HOME) / $1 in fixtures is intentional
# Tests for Makefile.template (lint level 3: make lint / make test) against a tiny fixture repo.
# Uses real tools. `make lint` runs `pre-commit run --all-files` first: real pre-commit when
# installed, otherwise the stand-in tests/fake-pre-commit.py (which runs the same hook entries).
# Every check is broken on its own and the test asserts that THAT tool reported the failure,
# so one tool failing can never hide another that cannot fail.
# MAKE_BIN=<path> selects make; skipped if make is not installed.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

TPL="$LOOPKIT_DIR/Makefile.template"
PCT="$LOOPKIT_DIR/pre-commit-config.yaml.template"
PATH="$PATH:$HOME/.local/bin"

echo "== static checks (no make needed)"
grep -qx 'LOOPKIT ?= $(HOME)/work/loopkit' "$TPL" && ok "LOOPKIT defaults to \$HOME/work/loopkit" || bad "LOOPKIT default"
grep -qE 'jscpd|/home/cm' "$TPL" && bad "template mentions jscpd or /home/cm" || ok "no jscpd, no hard-coded home"
grep -qE '^	pre-commit run --all-files' "$TPL" && ok "make lint runs pre-commit run --all-files first" || bad "make lint does not run pre-commit"
for t in ruff mypy shellcheck hadolint gitleaks; do
  grep -q "entry: $t" "$PCT" && ok "pre-commit template runs $t" || bad "pre-commit template missing $t"
done
for t in pylint bandit semgrep pytest pip-audit; do
  grep -q "$t" "$TPL" && ok "Makefile runs $t" || bad "Makefile missing $t"
done

MAKE_BIN="${MAKE_BIN:-$(command -v make || true)}"
[ -n "$MAKE_BIN" ] || { echo; echo "passed=$PASS failed=$FAIL"; [ "$FAIL" -eq 0 ] || exit 1; skip_test "make not installed (static checks passed: $PASS)"; }
for t in ruff mypy pylint bandit semgrep shellcheck hadolint gitleaks pytest pip-audit python3; do
  command -v "$t" >/dev/null 2>&1 || skip_test "$t not installed"
done
if command -v pre-commit >/dev/null 2>&1; then
  ok "using real $(pre-commit --version)"
else
  python3 -c 'import yaml' 2>/dev/null || skip_test "pre-commit not installed and python3 yaml missing for the stand-in"
  stub pre-commit 'exec python3 "'"$LOOPKIT_DIR"'/tests/fake-pre-commit.py" "$@"'
  echo "NOTE  real pre-commit is not installed; using tests/fake-pre-commit.py (install: uv tool install pre-commit)"
fi

R="$T/repo"
mkdir -p "$R/tests" "$R/golden" && cd "$R" || exit 1
git init -q -b claude/x .
cp "$TPL" Makefile
cp "$PCT" .pre-commit-config.yaml
cat >app.py <<'PY'
"""Tiny app."""


def add(a: int, b: int) -> int:
    """Add two numbers."""
    return a + b
PY
cat >tests/test_app.py <<'PY'
from app import add


def test_add() -> None:
    assert add(2, 3) == 5
PY
printf '[pytest]\npythonpath = .\n' >pytest.ini
printf '#!/usr/bin/env bash\nexit 0\n' >golden/run.sh && chmod +x golden/run.sh
cat >rules.yml <<'YML'
rules:
  - id: no-eval
    pattern: eval(...)
    message: eval is forbidden
    languages: [python]
    severity: ERROR
  - id: no-forbidden-marker
    pattern: forbidden_marker(...)
    message: forbidden_marker is forbidden
    languages: [python]
    severity: ERROR
YML
git add -A && git -c user.name=t -c user.email=t@t commit -q -m init && git branch staging
mk() { "$MAKE_BIN" --no-print-directory SEMGREP_CONFIG=rules.yml "$@"; }

# fails_with <target> <regex> <label>: make fails AND the output shows that check failing.
fails_with() {
  mk "$1" >"$T/out" 2>&1; local rc=$?
  if [ "$rc" -ne 0 ] && grep -qE -- "$2" "$T/out"; then ok "$3"; else bad "$3 (rc=$rc, missing /$2/)"; tail -n 12 "$T/out"; fi
}
reset_repo() { git reset -q --hard HEAD && git clean -q -fd -e golden; }

echo "== clean fixture passes make test"
mk test >"$T/out" 2>&1; rc=$?
expect_rc 0 "$rc" "make test passes on clean repo"
[ "$rc" -eq 0 ] || tail -n 25 "$T/out"
out="$(cat "$T/out")"
expect_contains "$out" "pip-audit: no declared runtime dependencies" "pip-audit skipped without declared deps"
expect_not_contains "$out" "Failed" "no pre-commit hook failed"
mk check >/dev/null 2>&1; expect_rc 0 $? "make check (what CI runs) passes on clean repo"

echo "== each level-3 check fails the build on its own"
printf 'import os\n' >>app.py
fails_with lint '^ruff check.*Failed' "ruff check: unused import"
mk check >"$T/out" 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -qE '^ruff check.*Failed' "$T/out" && ! grep -qE 'passed|collected' "$T/out" \
  && ok "make check stops at the lint failure (pytest never runs)" || bad "make check did not stop at lint (rc=$rc)"
reset_repo

printf 'x = [1,2]\n' >>app.py
fails_with lint '^ruff format.*Failed' "ruff format --check: unformatted code (lint-clean)"
reset_repo

printf '\n\ndef untyped(x):\n    return x\n' >>app.py
fails_with lint '^mypy.*Failed' "mypy --strict: untyped def"
reset_repo

for f in dup_a dup_b; do
  cat >"$f.py" <<'PY'
"""Duplicated module."""


def compute(values: list[int]) -> int:
    """Combine values."""
    total = 0
    for value in values:
        if value % 2 == 0:
            square = value * value
            total += square
        elif value % 3 == 0:
            total += value
        else:
            total -= 1
    return total
PY
done
git add dup_a.py dup_b.py
fails_with lint 'Similar lines|duplicate-code|R0801' "pylint duplicate-code: two copies of the same function"
reset_repo

printf '"""Shell."""\n\nimport subprocess\n\n\ndef run() -> int:\n    """Run."""\n    return subprocess.call("ls", shell=True)\n' >sh.py && git add sh.py
fails_with lint 'Issue: \[B602' "bandit: subprocess with shell=True (semgrep rules do not match it)"
reset_repo

printf '"""Marker."""\n\n\ndef forbidden_marker() -> int:\n    """Marker."""\n    return 1\n\n\nVALUE = forbidden_marker()\n' >marker.py && git add marker.py
fails_with lint 'no-forbidden-marker|forbidden_marker is forbidden' "semgrep: rule match that bandit ignores"
reset_repo

printf '#!/bin/sh\necho $1\n' >run.sh && git add run.sh
fails_with lint '^shellcheck.*Failed' "shellcheck: unquoted var"
reset_repo

printf 'FROM python:3.12\nRUN pip install flask\nCMD python app.py\n' >Dockerfile && git add Dockerfile
fails_with lint '^hadolint.*Failed' "hadolint: bad Dockerfile"
reset_repo

printf 'GREETING = "ghp_%s"\n' "q7Zx2Lm9Vb4Nc8Rt1Yw6Pk3Hs5Jd0Gf2Ea7u" >leak.py  # 36 chars; a name bandit ignores
git add leak.py && git -c user.name=t -c user.email=t@t commit -q -m leak
fails_with lint '^gitleaks.*Failed' "gitleaks: committed token"
git reset -q --hard HEAD~1

printf 'def test_fail() -> None:\n    assert False\n' >tests/test_fail.py
fails_with test 'test_fail' "pytest: failing test fails make test"
rm tests/test_fail.py

mv golden/run.sh "$T/run.sh.bak"
expect_fail "golden: missing cases fail make test" mk test
mv "$T/run.sh.bak" golden/run.sh

printf 'y = 1  # noqa\n' >>app.py
expect_fail "noqa-count: new suppression fails" mk noqa-count
git checkout -q app.py

echo "== AUD-007: pip-audit findings fail make audit (stubbed, no network)"
stub pip-audit 'echo "pip-audit $*" >>"'"$T"'/pip-audit.calls"; echo "Found 1 known vulnerability in 1 package"; exit 1'
printf 'requests==2.0.0\n' >requirements.txt
fails_with audit 'Found 1 known vulnerability' "pip-audit: vulnerable requirements.txt fails make audit"
grep -qx 'pip-audit -r requirements.txt' "$T/pip-audit.calls" && ok "pip-audit audits requirements.txt" || bad "pip-audit not run on requirements.txt"
rm requirements.txt
printf '[project]\nname = "x"\nversion = "0"\ndependencies = ["requests==2.0.0"]\n' >pyproject.toml
fails_with audit 'Found 1 known vulnerability' "pip-audit: vulnerable [project] dependencies fail make audit"
grep -qx 'pip-audit .' "$T/pip-audit.calls" && ok "pip-audit audits the [project]" || bad "pip-audit not run on the [project]"
rm pyproject.toml "$STUB/pip-audit"

rm .pre-commit-config.yaml
fails_with lint 'pre-commit' "missing .pre-commit-config.yaml fails make lint"
git checkout -q .pre-commit-config.yaml
mk lint >/dev/null 2>&1; expect_rc 0 $? "clean again at the end"

finish
