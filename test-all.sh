#!/usr/bin/env bash
# Runs every loopkit check: each script exists, is executable, passes shellcheck and has a
# test; then runs every tests/test-*.sh. A test that exits 77 is reported as SKIP.
# Usage: loopkit/test-all.sh [-v]     (-v prints each test's full output)
# Env:   PROTECT_CONFIG=<path> runs the protect-config tests against another copy of the hook.
#        SKILL_DIR=<path> checks another copy of the improvement-loop skill.
# Exit:  0 if nothing failed (SKIPs are listed), 1 otherwise.
set -uo pipefail
export PATH="$PATH:$HOME/.local/bin"
cd "$(dirname "$0")" || exit 1
VERBOSE=0
[ "${1:-}" = -v ] && VERBOSE=1

SCRIPTS=(engine.sh review.sh human-queue.sh notify.sh checkpoint.sh golden.sh noqa-count.sh
  protect-config.sh post-edit-lint.sh stop-check.sh check-repo-rules.sh gate1-check.sh
  bot-merge.sh check-live.sh staging-check.sh install-git-hooks.sh pre-push prune.sh changelog.sh install-host.sh
  test-all.sh)
TEMPLATES=(Makefile.template pre-commit-config.yaml.template)
FAILS=0
SKIPS=0
row() { printf '%-6s %-28s %s\n' "$1" "$2" "${3:-}"; }

echo "== scripts"
command -v shellcheck >/dev/null 2>&1 || { row FAIL shellcheck "not installed"; FAILS=$((FAILS + 1)); }
for s in "${SCRIPTS[@]}" "${TEMPLATES[@]}"; do
  problems=()
  [ -f "$s" ] || problems+=("missing")
  if [[ "$s" != *.template ]] && [ -f "$s" ]; then
    [ -x "$s" ] || problems+=("not executable")
    shellcheck "$s" >/dev/null 2>&1 || problems+=("shellcheck fails")
  fi
  name="${s%.sh}"; name="${name%.template}"
  [ "$s" = Makefile.template ] && name=makefile-template
  [ "$s" = pre-commit-config.yaml.template ] && name=pre-commit-config
  [ "$s" = test-all.sh ] || [ -x "tests/test-$name.sh" ] || problems+=("no tests/test-$name.sh")
  if [ "${#problems[@]}" -eq 0 ]; then row ok "$s"; else row FAIL "$s" "${problems[*]}"; FAILS=$((FAILS + 1)); fi
done
for t in tests/*.sh; do
  shellcheck "$t" >/dev/null 2>&1 || { row FAIL "$t" "shellcheck fails"; FAILS=$((FAILS + 1)); }
done
for t in tests/*.py; do
  python3 -m py_compile "$t" 2>/dev/null || { row FAIL "$t" "does not compile"; FAILS=$((FAILS + 1)); }
done

echo
echo "== tests"
LOG="$(mktemp -d)"
trap 'rm -rf "$LOG"' EXIT
for t in tests/test-*.sh; do
  name="$(basename "$t" .sh)"
  "$t" >"$LOG/$name" 2>&1
  rc=$?
  summary="$(grep -E '^passed=' "$LOG/$name" | tail -n 1)"
  case "$rc" in
    0) row PASS "$name" "$summary" ;;
    77) row SKIP "$name" "$(grep -E '^SKIP' "$LOG/$name" | tail -n 1 | sed 's/^SKIP  //')"; SKIPS=$((SKIPS + 1)) ;;
    *) row FAIL "$name" "${summary:-exit $rc}"; FAILS=$((FAILS + 1)); grep -E '^FAIL' "$LOG/$name" | sed 's/^/         /' ;;
  esac
  [ "$VERBOSE" -eq 1 ] && sed 's/^/    /' "$LOG/$name"
done

echo
if [ "$FAILS" -eq 0 ]; then
  echo "test-all: OK ($SKIPS skipped)"
else
  echo "test-all: $FAILS FAILED ($SKIPS skipped)"
fi
[ "$FAILS" -eq 0 ]
