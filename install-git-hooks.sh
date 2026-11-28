#!/usr/bin/env bash
# Installs loopkit's lint gate in a repo clone. Run once per clone (and per new clone).
# Usage: install-git-hooks.sh [repo-dir]          (default: the current directory)
#   - <hooks>/pre-push   -> symlink to loopkit/pre-push (refuses main/staging, runs make lint)
#   - <hooks>/pre-commit -> `pre-commit install` (fast checks on every commit), when installed
#   - .pre-commit-config.yaml from loopkit/pre-commit-config.yaml.template, if the repo has none
#     (commit it in a PR; agents cannot edit it afterwards)
# An existing different hook is moved aside to <name>.pre-loopkit, never deleted.
# Refuses if core.hooksPath is set (hooks there would replace the repo's own).
# Exit: 0 installed (warnings are printed), 1 error.
set -euo pipefail
export PATH="$PATH:$HOME/.local/bin"
LOOPKIT="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
REPO="${1:-.}"

die() { echo "install-git-hooks: $*" >&2; exit 1; }

git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$REPO is not a git work tree"
TOP="$(git -C "$REPO" rev-parse --show-toplevel)"
if HP="$(git -C "$TOP" config --get core.hooksPath)"; then
  die "core.hooksPath is set to '$HP'; unset it (git config --unset core.hooksPath) and re-run"
fi
HOOKS="$(git -C "$TOP" rev-parse --path-format=absolute --git-path hooks)"
mkdir -p "$HOOKS"

# 1. pre-push -> loopkit/pre-push
if [ "$(realpath -e "$HOOKS/pre-push" 2>/dev/null || true)" = "$LOOPKIT/pre-push" ]; then
  echo "ok    pre-push already links to $LOOPKIT/pre-push"
else
  if [ -e "$HOOKS/pre-push" ] || [ -L "$HOOKS/pre-push" ]; then
    mv "$HOOKS/pre-push" "$HOOKS/pre-push.pre-loopkit"
    echo "moved existing pre-push hook to $HOOKS/pre-push.pre-loopkit"
  fi
  ln -s "$LOOPKIT/pre-push" "$HOOKS/pre-push"
  echo "ok    pre-push -> $LOOPKIT/pre-push"
fi

# 2. .pre-commit-config.yaml
if [ -f "$TOP/.pre-commit-config.yaml" ]; then
  if cmp -s "$TOP/.pre-commit-config.yaml" "$LOOPKIT/pre-commit-config.yaml.template"; then
    echo "ok    .pre-commit-config.yaml matches the loopkit template"
  else
    echo "WARN  .pre-commit-config.yaml differs from $LOOPKIT/pre-commit-config.yaml.template (kept as is)"
  fi
else
  cp "$LOOPKIT/pre-commit-config.yaml.template" "$TOP/.pre-commit-config.yaml"
  echo "ok    created .pre-commit-config.yaml from the loopkit template (commit it in a PR)"
fi

# 3. pre-commit hook
if command -v pre-commit >/dev/null 2>&1; then
  if [ -e "$HOOKS/pre-commit" ] && ! grep -q 'pre-commit' "$HOOKS/pre-commit" 2>/dev/null; then
    mv "$HOOKS/pre-commit" "$HOOKS/pre-commit.pre-loopkit"
    echo "moved existing pre-commit hook to $HOOKS/pre-commit.pre-loopkit"
  fi
  (cd "$TOP" && pre-commit install --hook-type pre-commit >/dev/null)
  echo "ok    pre-commit hook installed (pre-commit $(pre-commit --version | awk '{print $2}'))"
else
  echo "WARN  pre-commit is not installed: no commit-time checks, and make lint (and so every push) fails until it is."
  echo "      Install it as the human: uv tool install pre-commit"
fi
echo "done: lint gate installed in $TOP"
