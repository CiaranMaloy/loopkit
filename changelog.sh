#!/usr/bin/env bash
# Changelog for the promotion PR (staging -> main): one line per squash-merged PR on staging
# since the last promotion, i.e. every non-merge commit on staging's first-parent history that
# main does not have yet, oldest first. Read-only (it fetches the two refs first).
# Usage: loopkit/changelog.sh [<base-ref> [<head-ref>]]   (default: origin/main origin/staging)
# Prints Markdown ("## Changes since the last promotion" + "- <subject>" lines).
set -euo pipefail

BASE="${1:-origin/main}"
HEAD="${2:-origin/staging}"
if [[ "$BASE" == origin/* ]] || [[ "$HEAD" == origin/* ]]; then
  git fetch -q origin "${BASE#origin/}" "${HEAD#origin/}" 2>/dev/null || true
fi
for r in "$BASE" "$HEAD"; do
  git rev-parse -q --verify "$r^{commit}" >/dev/null || { echo "Error: unknown ref '$r'" >&2; exit 2; }
done

mapfile -t lines < <(git log --first-parent --no-merges --reverse --format='- %s' "$BASE..$HEAD")
echo "## Changes since the last promotion"
echo
if [ "${#lines[@]}" -eq 0 ]; then
  echo "- none"
else
  printf '%s\n' "${lines[@]}"
fi
