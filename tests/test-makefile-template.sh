#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $(HOME) / $1 in fixtures is intentional
# Tests for Makefile.template (lint level 3: make lint / make test) against a tiny fixture repo.
# Uses real tools. MAKE_BIN=<path> selects make; skipped if make is not installed.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

TPL="$LOOPKIT_DIR/Makefile.template"
PATH="$PATH:$HOME/.local/bin"

echo "== static checks (no make needed)"
grep -qx 'LOOPKIT ?= $(HOME)/work/loopkit' "$TPL" && ok "LOOPKIT defaults to \$HOME/work/loopkit" || bad "LOOPKIT default"
grep -qE 'jscpd|/home/cm' "$TPL" && bad "template mentions jscpd or /home/cm" || ok "no jscpd, no hard-coded home"
for t in ruff mypy pylint bandit semgrep shellcheck hadolint gitleaks pytest pip-audit; do
  grep -q "$t" "$TPL" && ok "template runs $t" || bad "template missing $t"
done

MAKE_BIN="${MAKE_BIN:-$(command -v make || true)}"
[ -n "$MAKE_BIN" ] || { echo; echo "passed=$PASS failed=$FAIL"; [ "$FAIL" -eq 0 ] || exit 1; skip_test "make not installed (static checks passed: $PASS)"; }
for t in ruff mypy pylint bandit semgrep shellcheck hadolint gitleaks pytest pip-audit; do
  command -v "$t" >/dev/null 2>&1 || skip_test "$t not installed"
done

R="$T/repo"
mkdir -p "$R/tests" "$R/golden" && cd "$R" || exit 1
git init -q -b claude/x .
cp "$TPL" Makefile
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
YML
git add -A && git -c user.name=t -c user.email=t@t commit -q -m init && git branch staging
mk() { "$MAKE_BIN" --no-print-directory SEMGREP_CONFIG=rules.yml "$@"; }

echo "== clean fixture passes make test"
mk test >"$T/out" 2>&1; rc=$?
expect_rc 0 "$rc" "make test passes on clean repo"
[ "$rc" -eq 0 ] || tail -n 25 "$T/out"
out="$(cat "$T/out")"
expect_contains "$out" "hadolint: no Dockerfile" "hadolint skipped without Dockerfile"
# Note: the shellcheck step runs on the fixture's golden/run.sh; the unquoted-variable case below proves it can fail the build.
expect_contains "$out" "pip-audit: no declared runtime dependencies" "pip-audit skipped without declared deps"

echo "== each level-3 check can fail the build"
printf 'import os\n' >>app.py
expect_fail "ruff: unused import fails lint" mk lint
git checkout -q app.py

printf '\n\ndef untyped(x):\n    return x\n' >>app.py
expect_fail "mypy --strict: untyped def fails lint" mk lint
git checkout -q app.py

printf '\n\ndef run(code: str) -> object:\n    return eval(code)\n' >>app.py
expect_fail "bandit/semgrep: eval fails lint" mk lint
git checkout -q app.py

printf '#!/bin/sh\necho $1\n' >run.sh && git add run.sh
expect_fail "shellcheck: unquoted var fails lint" mk lint
git rm -q -f run.sh

printf 'FROM python:3.12\nRUN pip install flask\nCMD python app.py\n' >Dockerfile && git add Dockerfile
expect_fail "hadolint: bad Dockerfile fails lint" mk lint
git rm -q -f Dockerfile

printf 'TOKEN = "ghp_%s"\n' "R4nd0mF4k3T0k3nV4lu3F0rT3st1ngOnly0" >leak.py
git add leak.py && git -c user.name=t -c user.email=t@t commit -q -m leak
expect_fail "gitleaks: committed token fails lint" mk lint
git reset -q --hard HEAD~1

printf 'def test_fail() -> None:\n    assert False\n' >tests/test_fail.py
expect_fail "pytest: failing test fails make test" mk test
rm tests/test_fail.py

mv golden/run.sh "$T/run.sh.bak"
expect_fail "golden: missing cases fail make test" mk test
mv "$T/run.sh.bak" golden/run.sh

printf 'y = 1  # noqa\n' >>app.py
expect_fail "noqa-count: new suppression fails" mk noqa-count
git checkout -q app.py

finish
