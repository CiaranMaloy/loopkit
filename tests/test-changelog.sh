#!/usr/bin/env bash
# Tests for changelog.sh: one line per squash-merged PR on staging since the last promotion.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

CL="$LOOPKIT_DIR/changelog.sh"
R="$T/repo"
mkdir -p "$R" && cd "$R" || exit 1
g() { git -c user.name=t -c user.email=t@t "$@"; }
git init -q -b main .
g commit -q --allow-empty -m "init"
git branch staging
git checkout -q staging
g commit -q --allow-empty -m "feat: old thing (#1)"
git checkout -q main
g merge -q --no-ff --no-edit -m "Merge staging (promotion 1)" staging
git checkout -q staging
g commit -q --allow-empty -m "feat: ratings (#4)"
g commit -q --allow-empty -m "fix: login redirect (#5)"

out="$("$CL" main staging)"; expect_rc 0 $? "changelog runs"
expect_contains "$out" "## Changes since the last promotion" "heading"
expect_contains "$out" "- feat: ratings (#4)" "PR 4 listed"
expect_contains "$out" "- fix: login redirect (#5)" "PR 5 listed"
expect_not_contains "$out" "old thing" "PRs from the last promotion are not repeated"
[ "$(grep -c '^- ' <<<"$out")" -eq 2 ] && ok "exactly one line per PR" || bad "line count: $(grep -c '^- ' <<<"$out")"
[ "$(grep '^- ' <<<"$out" | head -n 1)" = "- feat: ratings (#4)" ] && ok "oldest first" || bad "order"

git checkout -q main
g merge -q --no-ff --no-edit -m "Merge staging (promotion 2)" staging
out="$("$CL" main staging)"
expect_contains "$out" "- none" "nothing new after a promotion"
"$CL" main nosuchref >/dev/null 2>&1; expect_rc 2 $? "unknown ref rejected"

finish
