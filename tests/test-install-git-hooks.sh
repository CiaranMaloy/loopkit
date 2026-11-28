#!/usr/bin/env bash
# shellcheck disable=SC2016  # stub bodies are single-quoted on purpose
# Tests for install-git-hooks.sh: installs the lint gate in throwaway repos.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

INST="$LOOPKIT_DIR/install-git-hooks.sh"
TPL="$LOOPKIT_DIR/pre-commit-config.yaml.template"
GIT_ID=(-c user.name=t -c user.email=t@t)
R="$T/repo"
mkdir -p "$R" && git -C "$R" init -q -b feature
git -C "$R" "${GIT_ID[@]}" commit -q --allow-empty -m init
stub pre-commit 'echo "$*" >>"'"$T"'/pc.log"; [ "$1" = --version ] && echo "pre-commit 9.9.9"; exit 0'

echo "== fresh install"
out="$("$INST" "$R" 2>&1)"; expect_rc 0 $? "installs"
[ "$(realpath "$R/.git/hooks/pre-push")" = "$(realpath "$LOOPKIT_DIR/pre-push")" ] && ok "pre-push links to loopkit/pre-push" || bad "pre-push link wrong"
cmp -s "$R/.pre-commit-config.yaml" "$TPL" && ok ".pre-commit-config.yaml created from the template" || bad "config not created"
expect_contains "$(cat "$T/pc.log")" "install --hook-type pre-commit" "pre-commit install for the commit hook"
expect_contains "$out" "commit it in a PR" "tells the human to commit the config"

echo "== idempotent, never overwrites"
out="$("$INST" "$R" 2>&1)"; expect_rc 0 $? "second run"
expect_contains "$out" "already links" "recognises its own hook"
echo "# local tweak" >>"$R/.pre-commit-config.yaml"
out="$("$INST" "$R" 2>&1)"
expect_contains "$out" "WARN  .pre-commit-config.yaml differs" "existing different config kept with a warning"
expect_contains "$(cat "$R/.pre-commit-config.yaml")" "# local tweak" "config not overwritten"

echo "== an existing foreign pre-push hook is moved aside"
R2="$T/repo2"
mkdir -p "$R2" && git -C "$R2" init -q -b feature
printf '#!/bin/sh\necho mine\n' >"$R2/.git/hooks/pre-push" && chmod +x "$R2/.git/hooks/pre-push"
"$INST" "$R2" >/dev/null 2>&1; expect_rc 0 $? "installs over a foreign hook"
expect_contains "$(cat "$R2/.git/hooks/pre-push.pre-loopkit")" "echo mine" "old hook kept as pre-push.pre-loopkit"

echo "== worktrees share the hook"
git -C "$R" worktree add -q "$T/wt" -b wt-branch 2>/dev/null
"$INST" "$T/wt" >/dev/null 2>&1; expect_rc 0 $? "install from a worktree"
hooks="$(git -C "$T/wt" rev-parse --path-format=absolute --git-path hooks)"
[ "$(realpath "$hooks/pre-push")" = "$(realpath "$LOOPKIT_DIR/pre-push")" ] && ok "worktree resolves to the shared pre-push" || bad "worktree hook missing"

echo "== refusals"
R3="$T/repo3"
mkdir -p "$R3" && git -C "$R3" init -q -b feature && git -C "$R3" config core.hooksPath /tmp/elsewhere
out="$("$INST" "$R3" 2>&1)"; expect_rc 1 $? "refuses when core.hooksPath is set"
expect_contains "$out" "core.hooksPath" "names the problem"
mkdir -p "$T/plain"
"$INST" "$T/plain" >/dev/null 2>&1; expect_rc 1 $? "refuses a directory that is not a git repo"

echo "== without pre-commit"
rm "$STUB/pre-commit"
if command -v pre-commit >/dev/null 2>&1; then
  ok "real pre-commit is installed on this host (missing-pre-commit warning not exercised)"
else
  R4="$T/repo4"
  mkdir -p "$R4" && git -C "$R4" init -q -b feature
  out="$("$INST" "$R4" 2>&1)"; expect_rc 0 $? "still installs the pre-push gate"
  expect_contains "$out" "uv tool install pre-commit" "tells the human how to install pre-commit"
fi

finish
