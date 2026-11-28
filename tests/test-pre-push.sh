#!/usr/bin/env bash
# Tests for pre-push (the lint gate): real git pushes to a throwaway bare remote.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

GIT_ID=(-c user.name=t -c user.email=t@t)
ORIGIN="$T/origin.git"
git init -q --bare "$ORIGIN"
R="$T/repo"
mkdir -p "$R" && cd "$R" || exit 1
git init -q -b feature
git remote add origin "$ORIGIN"
# make lint fails while a file named LINT_FAIL exists (tracked or not).
printf 'lint:\n\t@if [ -f LINT_FAIL ]; then echo "lint: findings"; exit 1; fi; echo "lint: clean"\n' >Makefile
git add Makefile && git "${GIT_ID[@]}" commit -q -m init
git push -q --no-verify origin HEAD:refs/heads/staging
"$LOOPKIT_DIR/install-git-hooks.sh" . >/dev/null
remote_has() { git --git-dir="$ORIGIN" rev-parse --verify -q "refs/heads/$1" >/dev/null; }

echo "== lint passes -> push allowed"
git push -u origin feature >"$T/out" 2>&1; rc=$?
expect_rc 0 "$rc" "push of a clean feature branch"
expect_contains "$(cat "$T/out")" "lint gate passed" "pre-push ran the lint gate"
remote_has feature && ok "branch reached the remote" || bad "branch missing on remote"

echo "== lint fails -> push refused"
git checkout -q -b claude/bad
touch LINT_FAIL && git add LINT_FAIL && git "${GIT_ID[@]}" commit -q -m bad
git push origin claude/bad >"$T/out" 2>&1; rc=$?
expect_rc 1 "$rc" "push refused when make lint fails"
expect_contains "$(cat "$T/out")" "make lint failed" "says make lint failed"
remote_has claude/bad && bad "failing branch reached the remote" || ok "failing branch never reached the remote"
git push --no-verify -q origin claude/bad 2>/dev/null && ok "--no-verify skips git hooks (so protect-config.sh blocks --no-verify)" || bad "--no-verify push failed"
git checkout -q feature

echo "== protected branches refused even when lint passes"
git "${GIT_ID[@]}" commit -q --allow-empty -m c2   # something new to push (git skips hooks when up to date)
git push origin HEAD:staging >"$T/out" 2>&1; expect_rc 1 $? "push to staging refused"
expect_contains "$(cat "$T/out")" "not allowed" "explains why"
git push origin HEAD:refs/heads/main >/dev/null 2>&1; expect_rc 1 $? "push to main refused"
git push origin --delete staging >/dev/null 2>&1; expect_rc 1 $? "deleting staging refused"
remote_has staging && ok "staging still on the remote" || bad "staging was deleted"
remote_has main && bad "main was created" || ok "main never created"
LOOPKIT_HUMAN_PUSH=1 git push -q origin HEAD:refs/heads/master 2>/dev/null; expect_rc 0 $? "human override (LOOPKIT_HUMAN_PUSH=1) still possible"

echo "== only the checked-out, committed state is pushed"
git "${GIT_ID[@]}" commit -q --allow-empty -m c3
echo "x" >>Makefile
git push origin feature >"$T/out" 2>&1; expect_rc 1 $? "uncommitted tracked changes refused"
expect_contains "$(cat "$T/out")" "uncommitted changes" "explains uncommitted changes"
git checkout -q -- Makefile
git branch other
git checkout -q -b third && git "${GIT_ID[@]}" commit -q --allow-empty -m third && git checkout -q feature
git push origin third >"$T/out" 2>&1; expect_rc 1 $? "pushing a branch that is not checked out refused"
expect_contains "$(cat "$T/out")" "only the checked-out commit" "explains HEAD-only rule"

echo "== tags and feature deletions skip lint"
git tag v1 claude/bad
git push -q origin v1 2>/dev/null; expect_rc 0 $? "tag push allowed"
git push -q origin --delete claude/bad 2>/dev/null; expect_rc 0 $? "deleting a feature branch allowed"

echo "== no lint target -> pre-commit, else refused"
N="$T/nolint"
mkdir -p "$N" && cd "$N" || exit 1
git init -q -b feature && git remote add origin "$ORIGIN"
git "${GIT_ID[@]}" commit -q --allow-empty -m init
"$LOOPKIT_DIR/install-git-hooks.sh" . >/dev/null
rm -f .pre-commit-config.yaml
git push origin HEAD:refs/heads/nolint >"$T/out" 2>&1; expect_rc 1 $? "no make lint and no pre-commit config: refused"
expect_contains "$(cat "$T/out")" "install-git-hooks.sh" "points at the installer"
"$LOOPKIT_DIR/install-git-hooks.sh" . >/dev/null
stub pre-commit 'echo "pre-commit $*" >>"'"$T"'/pc.log"; [ ! -f FAIL ]'
git push -q origin HEAD:refs/heads/nolint 2>/dev/null; expect_rc 0 $? "pre-commit passes: push allowed"
expect_contains "$(cat "$T/pc.log")" "run --all-files" "ran pre-commit run --all-files"
touch FAIL && git add FAIL && git "${GIT_ID[@]}" commit -q -m f
git push origin HEAD:refs/heads/nolint >/dev/null 2>&1; expect_rc 1 $? "pre-commit fails: push refused"

finish
