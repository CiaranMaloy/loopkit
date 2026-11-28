#!/usr/bin/env bash
# Shared helpers for loopkit tests. Source from a test script:
#   . "$(dirname "$0")/lib.sh"
# Provides: LOOPKIT_DIR, T (temp dir, removed on exit), STUB (dir first on PATH),
#           stub <name> <body>, ok, bad, expect_rc, expect_contains, expect_not_contains,
#           skip_test <reason>, finish.
set -uo pipefail

LOOPKIT_DIR="${LOOPKIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
STUB="$T/stub-bin"
mkdir -p "$STUB"
export PATH="$STUB:$PATH"
# prune.sh (run by engine.sh) must never touch the real ~/work/loopkit-audit from a test.
export LOOPKIT_AUDIT_DIR="$T/loopkit-audit"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*"; }

# stub <name> <bash body>: creates an executable stub that shadows the real command.
stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$STUB/$1"
  chmod +x "$STUB/$1"
}

# expect_rc <want> <got> <label>
expect_rc() {
  if [ "$1" = "$2" ]; then ok "$3 (exit $2)"; else bad "$3 (want exit $1, got $2)"; fi
}

# expect_contains <haystack> <needle> <label>
expect_contains() {
  if grep -qF -- "$2" <<<"$1"; then ok "$3"; else bad "$3 (missing: $2)"; fi
}

# expect_not_contains <haystack> <needle> <label>
expect_not_contains() {
  if grep -qF -- "$2" <<<"$1"; then bad "$3 (unexpected: $2)"; else ok "$3"; fi
}

# expect_fail <label> <command...>: passes when the command exits non-zero.
expect_fail() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then bad "$label (command succeeded)"; else ok "$label"; fi
}

# skip_test <reason>: whole test file is skipped (exit 77, reported as SKIP by test-all.sh).
skip_test() {
  echo "SKIP  $*"
  exit 77
}

finish() {
  echo
  echo "passed=$PASS failed=$FAIL"
  [ "$FAIL" -eq 0 ]
}
