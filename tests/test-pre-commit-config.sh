#!/usr/bin/env bash
# shellcheck disable=SC2016  # fixture shell code and stub bodies are single-quoted on purpose
# Tests for pre-commit-config.yaml.template: structure, and that every hook can fail on its
# own in a fixture repo. Uses real pre-commit when installed; otherwise the stand-in
# tests/fake-pre-commit.py runs the same hook entries (and says so).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

TPL="$LOOPKIT_DIR/pre-commit-config.yaml.template"
PATH="$PATH:$HOME/.local/bin"
python3 -c 'import yaml' 2>/dev/null || skip_test "python3 yaml module not available"

echo "== structure"
q() { python3 -c "import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); $1" "$TPL"; }
ids="$(q "print(' '.join(h['id'] for r in d['repos'] for h in r['hooks']))")"
[ "$ids" = "ruff ruff-format mypy shellcheck hadolint gitleaks" ] && ok "hooks: $ids" || bad "unexpected hooks: $ids"
[ "$(q "print({r['repo'] for r in d['repos']})")" = "{'local'}" ] && ok "only local hooks (nothing downloaded at commit time)" || bad "non-local repo in template"
[ "$(q "print({h['language'] for r in d['repos'] for h in r['hooks']})")" = "{'system'}" ] && ok "every hook is language: system" || bad "non-system hook"
grep -q 'entry: ruff format --check' "$TPL" && ok "ruff format only checks (never rewrites at commit)" || bad "ruff format is not --check"
grep -q 'entry: mypy --strict' "$TPL" && ok "mypy --strict" || bad "mypy not strict"
grep -q 'entry: gitleaks detect' "$TPL" && ok "gitleaks scans history" || bad "gitleaks entry"
for t in $(q "print(' '.join(sorted({h['entry'].split()[0] for r in d['repos'] for h in r['hooks']})))"); do
  command -v "$t" >/dev/null 2>&1 && ok "tool installed on host: $t" || bad "tool missing on host: $t"
done

echo "== every hook can fail on its own"
if command -v pre-commit >/dev/null 2>&1; then
  ok "using real $(pre-commit --version)"
  pre-commit validate-config "$TPL" >/dev/null 2>&1 && ok "pre-commit validate-config" || bad "validate-config failed"
else
  stub pre-commit 'exec python3 "'"$LOOPKIT_DIR"'/tests/fake-pre-commit.py" "$@"'
  echo "NOTE  real pre-commit is not installed; using tests/fake-pre-commit.py (install: uv tool install pre-commit)"
fi
R="$T/repo"
mkdir -p "$R" && cd "$R" || exit 1
git init -q -b feature
cp "$TPL" .pre-commit-config.yaml
printf '"""App."""\n\n\ndef add(a: int, b: int) -> int:\n    """Add."""\n    return a + b\n' >app.py
git add -A && git -c user.name=t -c user.email=t@t commit -q -m init
pre-commit run --all-files >"$T/out" 2>&1; rc=$?
expect_rc 0 "$rc" "clean fixture passes"
[ "$rc" -eq 0 ] || tail -n 15 "$T/out"

# fails <hook name> <label>: pre-commit fails and reports that hook as Failed.
fails() {
  pre-commit run --all-files >"$T/out" 2>&1; local rc=$?
  if [ "$rc" -ne 0 ] && grep -E "^$1" "$T/out" | grep -q Failed; then ok "$2"; else bad "$2 (rc=$rc)"; tail -n 8 "$T/out"; fi
}
printf 'import os\n' >>app.py
fails "ruff check" "ruff: unused import fails"
git checkout -q app.py
printf 'x = [1,2]\n' >>app.py
fails "ruff format" "ruff format --check: unformatted code fails"
git checkout -q app.py
printf '\n\ndef untyped(x):\n    return x\n' >>app.py
fails "mypy" "mypy --strict: untyped def fails"
git checkout -q app.py
printf '#!/bin/sh\necho $1\n' >run.sh && git add run.sh
fails "shellcheck" "shellcheck: unquoted variable fails"
git rm -q -f run.sh
printf 'FROM python:3.12\nRUN pip install flask\nCMD python app.py\n' >Dockerfile && git add Dockerfile
fails "hadolint" "hadolint: bad Dockerfile fails"
git rm -q -f Dockerfile
printf 'GREETING = "ghp_%s"\n' "q7Zx2Lm9Vb4Nc8Rt1Yw6Pk3Hs5Jd0Gf2Ea7u" >leak.py  # 36 chars; a name bandit ignores
git add leak.py && git -c user.name=t -c user.email=t@t commit -q -m leak
fails "gitleaks" "gitleaks: committed token fails"
git reset -q --hard HEAD~1
pre-commit run --all-files >/dev/null 2>&1; expect_rc 0 $? "clean again after reverting"

finish
