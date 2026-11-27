#!/usr/bin/env bash
# Enforces that # noqa and # type: ignore suppressions do not increase over baseline.
# Usage: loopkit/noqa-count.sh [base-ref]
set -euo pipefail

BASE_REF="${1:-}"
BASELINE_FILE=".noqa-baseline"
PATTERN='#[[:space:]]*(noqa|type:[[:space:]]*ignore)'

count_working_tree() {
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    local files count
    mapfile -t files < <(git ls-files --cached --others --exclude-standard -- '*.py')
    if [ "${#files[@]}" -eq 0 ]; then
      echo 0
      return
    fi
    count="$(awk -v pat="$PATTERN" '$0 ~ pat { n++ } END { print n + 0 }' "${files[@]}" 2>/dev/null)"
    echo "$count"
  else
    local -a files=()
    mapfile -t files < <(find . -name '*.py' -not -path '*/.venv/*' -not -path '*/.git/*' -not -path '*/node_modules/*')
    if [ "${#files[@]}" -eq 0 ]; then
      echo 0
      return
    fi
    local count
    count="$(awk -v pat="$PATTERN" '$0 ~ pat { n++ } END { print n + 0 }' "${files[@]}" 2>/dev/null)"
    echo "$count"
  fi
}

count_git_ref() {
  local ref="$1"
  local matches
  matches="$(git grep -hE "$PATTERN" "$ref" -- '*.py' 2>/dev/null || true)"
  if [ -z "$matches" ]; then
    echo 0
  else
    printf '%s\n' "$matches" | wc -l | tr -d ' '
  fi
}

CURRENT="$(count_working_tree)"

if [ -z "$BASE_REF" ] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git rev-parse --verify --quiet staging >/dev/null; then
    BASE_REF="staging"
  elif git rev-parse --verify --quiet origin/staging >/dev/null; then
    BASE_REF="origin/staging"
  elif git rev-parse --verify --quiet main >/dev/null; then
    BASE_REF="main"
  elif git rev-parse --verify --quiet origin/main >/dev/null; then
    BASE_REF="origin/main"
  fi
fi

if [ -n "$BASE_REF" ] && git rev-parse --verify --quiet "$BASE_REF" >/dev/null 2>&1; then
  BASELINE="$(count_git_ref "$BASE_REF")"
  SOURCE="git ref '$BASE_REF'"
elif [ -f "$BASELINE_FILE" ]; then
  BASELINE="$(tr -d '[:space:]' <"$BASELINE_FILE")"
  SOURCE="$BASELINE_FILE"
else
  echo "noqa/type:ignore count: ${CURRENT} (no baseline ref or ${BASELINE_FILE} found; pass)"
  exit 0
fi

echo "noqa/type:ignore count: current=${CURRENT}, baseline=${BASELINE} (${SOURCE})"
if [ "$CURRENT" -gt "$BASELINE" ]; then
  echo "FAIL: suppression count increased by $((CURRENT - BASELINE)). Remove new '# noqa' / '# type: ignore' comments." >&2
  exit 1
fi
echo "PASS: suppression count did not increase."
