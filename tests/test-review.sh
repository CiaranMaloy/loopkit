#!/usr/bin/env bash
# Tests for review.sh with stub make, gh, claude and agy (no network, no model calls).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

REVIEW="$LOOPKIT_DIR/review.sh"
W="$T/repo"
mkdir -p "$W"
cd "$W" || exit 1
export LOOP_LOG_DIR="$T/logs"

stub make "echo \"make \$*\" >>\"$T/calls\"; echo 'tests ran'; exit \${STUB_MAKE_RC:-0}"
stub gh "echo \"gh \$*\" >>\"$T/calls\"
case \"\$1 \$2\" in
  'pr view') cat \"$T/pr.json\" ;;
  'pr diff') printf 'diff --git a/app.py b/app.py\n+print(1)\n' ;;
  'pr comment') cp \"\${@: -1}\" \"$T/comment.md\" ;;
esac"
for e in claude agy; do
  stub "$e" "echo \"$e \$*\" >>\"$T/calls\"; printf '%s' \"\$2\" >\"$T/$e.prompt\"; echo '{\"verdict\":\"APPROVE\",\"engine\":\"$e\"}'"
done

pr_json() { # pr_json <headRef> <title>
  jq -n --arg h "$1" --arg t "$2" '{number: 7, title: $t, body: "", headRefName: $h, baseRefName: "staging",
    author: {login: "crabby-maloy"}, commits: [{messageHeadline: $t, messageBody: ""}]}' >"$T/pr.json"
}
reset() { rm -f "$T/calls" "$T"/*.prompt "$T/comment.md"; }
calls() { cat "$T/calls" 2>/dev/null; }

echo "== argument validation"
"$REVIEW" >/dev/null 2>&1; expect_rc 2 $? "no PR number -> usage"
"$REVIEW" --role nobody 7 >/dev/null 2>&1; expect_rc 2 $? "unknown role rejected"
"$REVIEW" --tier turbo 7 >/dev/null 2>&1; expect_rc 2 $? "bad tier rejected"

echo "== deterministic-first: no Makefile -> refuse, no model call"
reset; pr_json claude/x "feat: x"
"$REVIEW" --no-comment 7 >/dev/null 2>&1; expect_rc 1 $? "refuses without Makefile"
expect_not_contains "$(calls)" "agy " "no model called"

printf 'test:\n\ttrue\n' >Makefile

echo "== deterministic-first: make test fails -> abort, no model call, no gh"
reset
STUB_MAKE_RC=2 "$REVIEW" --no-comment 7 >/dev/null 2>"$T/err"; rc=$?
expect_rc 2 "$rc" "returns make's exit code"
expect_contains "$(cat "$T/err")" "ABORTED" "abort message"
expect_not_contains "$(calls)" "agy " "agy not called"
expect_not_contains "$(calls)" "claude " "claude not called"
expect_not_contains "$(calls)" "gh pr view" "PR not fetched"

echo "== claude-authored PR -> agy reviews (security role, high tier)"
reset; pr_json claude/fix-login "fix: login"
out="$("$REVIEW" --role security --no-comment 7 2>/dev/null)"; rc=$?
expect_rc 0 "$rc" "review runs"
expect_contains "$(calls)" "make test" "make test ran first"
expect_contains "$out" '"engine":"agy"' "agy was the reviewer"
expect_contains "$(calls)" "gemini-4-neon-high" "security uses high tier"
p="$(cat "$T/agy.prompt")"
expect_contains "$p" "Role: security" "prompt names role"
expect_contains "$p" "Security (\`security\`)" "security checklist injected from review-roles.md"
expect_contains "$p" "+print(1)" "PR diff included"
expect_contains "$p" "Do NOT modify files" "read-only rule in prompt"

echo "== agy-authored PR -> claude reviews (ux role, fast tier)"
reset; pr_json agy/new-ui "feat: ui"
out="$("$REVIEW" --role ux --no-comment 7 2>/dev/null)"
expect_contains "$out" '"engine":"claude"' "claude was the reviewer"
expect_contains "$(calls)" "sonnet" "ux uses fast tier"

echo "== project-manager gets plan.md and spec.md"
reset; pr_json claude/x "feat: x"; echo "PLAN-MARKER" >plan.md; echo "SPEC-MARKER" >spec.md
"$REVIEW" --role project-manager --no-comment 7 >/dev/null 2>&1
p="$(cat "$T/agy.prompt")"
expect_contains "$p" "PLAN-MARKER" "plan.md included"
expect_contains "$p" "SPEC-MARKER" "spec.md included"

echo "== default posts the review as a PR comment"
reset; pr_json claude/x "feat: x"
"$REVIEW" --role senior-engineer 7 >/dev/null 2>&1; rc=$?
expect_rc 0 "$rc" "comment mode runs"
expect_contains "$(calls)" "gh pr comment 7 --body-file" "gh pr comment called"
expect_contains "$(cat "$T/comment.md" 2>/dev/null)" "Cross-Model Review" "comment has header"

finish
