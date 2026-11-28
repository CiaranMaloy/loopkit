#!/usr/bin/env bash
# Level 2 (Stop) hook: runs ruff check + mypy + changed-file tests at end of turn, on every
# Python file the branch changes (working tree, index, untracked and commits not pushed yet).
# Supports BOTH:
#   - Antigravity Stop hook: checks continuationActive; returns {"decision":"continue","reason":"..."} (<=20 lines) on failure
#   - Claude Code Stop hook: prints <=20 lines to stderr and exits 2 on failure
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"
PAYLOAD="$(cat)"

IS_AGY=0
CONT_ACTIVE="false"
CWD=""
if jq -e 'has("terminationReason") or has("continuationActive")' >/dev/null 2>&1 <<<"$PAYLOAD"; then
  IS_AGY=1
  CONT_ACTIVE="$(jq -r '.continuationActive // false' <<<"$PAYLOAD")"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD")"
  # Avoid infinite continuation loops
  if [ "$CONT_ACTIVE" = "true" ]; then
    echo '{}'
    exit 0
  fi
else
  STOP_ACTIVE="$(jq -r '.stop_hook_active // false' <<<"$PAYLOAD" 2>/dev/null || echo false)"
  CWD="$(jq -r '.cwd // ""' <<<"$PAYLOAD" 2>/dev/null || echo '')"
  if [ "$STOP_ACTIVE" = "true" ]; then
    exit 0
  fi
fi

if [ -n "$CWD" ] && [ -d "$CWD" ]; then
  cd "$CWD"
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  [ "$IS_AGY" -eq 1 ] && echo '{}'
  exit 0
fi

# Every Python file this branch changes and that still exists (AUD-011):
#   - unstaged and staged changes, and untracked files;
#   - commits not pushed yet: against the upstream branch, or, with no upstream, against
#     origin/staging or origin/main (the branch's base). With no remote at all, only the
#     working tree and index are checked.
changed_py() {
  local base="" ref
  if git rev-parse --verify -q HEAD >/dev/null; then
    git diff -z --name-only --diff-filter=d HEAD -- '*.py'
    if git rev-parse --verify -q '@{upstream}' >/dev/null 2>&1; then
      base="$(git merge-base HEAD '@{upstream}' 2>/dev/null || true)"
    else
      for ref in origin/staging origin/main origin/master; do
        if git rev-parse --verify -q "$ref" >/dev/null; then
          base="$(git merge-base HEAD "$ref" 2>/dev/null || true)"
          break
        fi
      done
    fi
    [ -z "$base" ] || git diff -z --name-only --diff-filter=d "$base" HEAD -- '*.py'
  else
    git diff -z --cached --name-only --diff-filter=d -- '*.py'
  fi
  git ls-files -z --others --exclude-standard -- '*.py'
}
mapfile -d '' -t CHANGED_PY < <(changed_py | sort -zu | while IFS= read -r -d '' f; do [ -f "$f" ] && printf '%s\0' "$f"; done)

if [ "${#CHANGED_PY[@]}" -eq 0 ]; then
  [ "$IS_AGY" -eq 1 ] && echo '{}'
  exit 0
fi

FAIL_OUT=""
FAILED=0

if command -v ruff >/dev/null 2>&1; then
  if ! RUFF_OUT="$(ruff check "${CHANGED_PY[@]}" 2>&1)"; then
    FAILED=1
    FAIL_OUT+="$RUFF_OUT"$'\n'
  fi
fi

if command -v mypy >/dev/null 2>&1; then
  if ! MYPY_OUT="$(mypy --strict "${CHANGED_PY[@]}" 2>&1)"; then
    FAILED=1
    FAIL_OUT+="$MYPY_OUT"$'\n'
  fi
fi

mapfile -t CHANGED_TESTS < <(printf '%s\n' "${CHANGED_PY[@]}" | grep -E '(^|/)test_.*\.py$' || true)
if [ "${#CHANGED_TESTS[@]}" -gt 0 ] && command -v pytest >/dev/null 2>&1; then
  if ! TEST_OUT="$(pytest -q "${CHANGED_TESTS[@]}" 2>&1)"; then
    FAILED=1
    FAIL_OUT+="$TEST_OUT"$'\n'
  fi
fi

if [ "$FAILED" -eq 1 ]; then
  CAPPED="$(printf '%s\n' "$FAIL_OUT" | head -n 20)"
  if [ "$IS_AGY" -eq 1 ]; then
    jq -n --arg reason "$CAPPED" '{decision: "continue", reason: $reason}'
    exit 0
  else
    printf '%s\n' "$CAPPED" >&2
    exit 2
  fi
fi

[ "$IS_AGY" -eq 1 ] && echo '{}'
exit 0
