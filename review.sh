#!/usr/bin/env bash
# The loop's three model passes, each run by the OTHER engine to the PR author and each writing
# one file into .loop/runs/<run-id>/ (gitignored):
#   review      -> review.md      one combined code review (correctness vs AC, security, tests
#                                 that would fail if the code were broken, maintainability)
#   user-audit  -> user-audit.md  one realistic user persona driving the preview with Playwright
#                                 plus an axe-core check; top 10 issues
#   triage      -> triage.md      every finding labelled FIX / DEFER / DROP against plan.md;
#                                 DEFER lines go to BACKLOG.md, the PR body gets the FIX list
# Deterministic-first: review and user-audit run `make check` (lint, then tests; the required CI
# check) BEFORE any model call and stop if it fails. review.md and user-audit.md are capped at
# one page. The user audit runs only against a preview or staging URL, never a production port
# (808N / 908N). LOOP_AUTHOR_ENGINE is set for engine.sh so a quota fallback never makes the
# author review its own work.
# Usage:
#   loopkit/review.sh [--run <run-id>] [--tier high|fast] <PR-number>
#   loopkit/review.sh --user-audit --url <preview-url> [--run <run-id>] [--profile <p>] <PR-number>
#   loopkit/review.sh --triage [--run <run-id>] [--bugs-from <PR-number>] <PR-number>
# Env: LOOP_RUN_ID (instead of --run), LOOP_RUNS_DIR (default .loop/runs), REVIEW_ENGINE
#      (force the reviewer engine), PAGE_LINES (one page, default 60).
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"

MODE="review"
TIER=""
RUN_ID="${LOOP_RUN_ID:-}"
URL=""
PROFILE="default"
BUGS_PR=""
PR_NUMBER=""
RUNS_DIR="${LOOP_RUNS_DIR:-.loop/runs}"
PAGE_LINES="${PAGE_LINES:-60}"

usage() {
  echo "Usage: $0 [--run <run-id>] [--tier high|fast] <PR-number>" >&2
  echo "       $0 --user-audit --url <preview-url> [--run <run-id>] [--profile <p>] <PR-number>" >&2
  echo "       $0 --triage [--run <run-id>] [--bugs-from <PR-number>] <PR-number>" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --user-audit) MODE="user-audit"; shift ;;
    --triage) MODE="triage"; shift ;;
    --run) [ "$#" -ge 2 ] || usage; RUN_ID="$2"; shift 2 ;;
    --tier) [ "$#" -ge 2 ] || usage; TIER="$2"; shift 2 ;;
    --url) [ "$#" -ge 2 ] || usage; URL="$2"; shift 2 ;;
    --profile) [ "$#" -ge 2 ] || usage; PROFILE="$2"; shift 2 ;;
    --bugs-from) [ "$#" -ge 2 ] || usage; BUGS_PR="$2"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "Error: unknown option '$1'" >&2; usage ;;
    *) [ -z "$PR_NUMBER" ] || usage; PR_NUMBER="$1"; shift ;;
  esac
done

[[ "$PR_NUMBER" =~ ^[0-9]+$ ]] || usage
[ -z "$BUGS_PR" ] || [[ "$BUGS_PR" =~ ^[0-9]+$ ]] || usage
if ! [[ "$RUN_ID" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Error: give a run id with --run <run-id> or LOOP_RUN_ID (letters, digits, . _ -)." >&2
  exit 2
fi
TIER="${TIER:-high}"
case "$TIER" in high|fast) ;; *) echo "Error: tier must be 'high' or 'fast' (got '$TIER')" >&2; exit 2 ;; esac
if [ "$MODE" = user-audit ] && [ -z "$URL" ]; then
  echo "Error: --user-audit needs --url <preview-url>" >&2
  exit 2
fi
if [ "$MODE" = user-audit ] && [[ "$URL" =~ :(808|908)[0-9]([/?#]|$) ]]; then
  echo "Error: $URL is a production port (808N/908N). Audit the preview (818N/918N) or staging (828N/928N) only." >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_SH="$SCRIPT_DIR/engine.sh"
RUN_DIR="$RUNS_DIR/$RUN_ID"
mkdir -p "$RUN_DIR"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
PROMPT_FILE="$TMP_DIR/prompt.md"
OUT="$TMP_DIR/out.md"

# --- deterministic first ---------------------------------------------------------------------
PRECHECK_LOG="$TMP_DIR/precheck.txt"
PRECHECK_STATUS="not run (triage reads files only)"
precheck() {
  local target="check"
  if [ ! -f Makefile ] || ! grep -qE '^check:' Makefile; then
    echo "Error: no Makefile with a 'check:' target (lint, then tests) in $(pwd); refusing to run an unverified model pass." >&2
    exit 1
  fi
  echo "Precondition: running 'make $target' before any model call..." >&2
  set +e
  make "$target" >"$PRECHECK_LOG" 2>&1
  local rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    echo "ABORTED: 'make $target' failed (exit $rc). Fix deterministic checks before the $MODE pass." >&2
    tail -n 60 "$PRECHECK_LOG" >&2
    exit "$rc"
  fi
  PRECHECK_STATUS="PASSED (make $target exit 0)"
}
[ "$MODE" = triage ] || precheck

# --- PR and reviewer engine ------------------------------------------------------------------
PR_META_JSON="$TMP_DIR/pr-meta.json"
gh pr view "$PR_NUMBER" --json number,title,body,headRefName,baseRefName,author,commits >"$PR_META_JSON"
PR_TITLE="$(jq -r '.title // ""' "$PR_META_JSON")"
HEAD_REF="$(jq -r '.headRefName // ""' "$PR_META_JSON")"
BASE_REF="$(jq -r '.baseRefName // "staging"' "$PR_META_JSON")"

detect_reviewer_engine() {
  if [ -n "${REVIEW_ENGINE:-}" ]; then echo "$REVIEW_ENGINE"; return; fi
  local signals
  signals="$(jq -r '[.headRefName, .title, .body, (.commits[]?.messageHeadline // ""), (.commits[]?.messageBody // "")] | join("\n")' "$PR_META_JSON")"
  if [[ "$HEAD_REF" == agy/* ]] || printf '%s\n' "$signals" | grep -qiE 'antigravity|co-authored-by:.*(gemini|antigravity)|^agy/'; then
    echo "claude"
  else
    echo "agy"
  fi
}
REVIEWER_ENGINE="$(detect_reviewer_engine)"
echo "$MODE for PR #${PR_NUMBER} (${HEAD_REF} -> ${BASE_REF}), run ${RUN_ID}, by ${REVIEWER_ENGINE} (tier ${TIER})" >&2

plan_text() {
  if [ -f "$RUN_DIR/plan.md" ]; then cat "$RUN_DIR/plan.md"
  elif [ -f plan.md ]; then cat plan.md
  else echo "(no plan.md found)"
  fi
}

header() {
  cat <<EOF
You are the independent reviewer for Pull Request #${PR_NUMBER} ("${PR_TITLE}", ${HEAD_REF} -> ${BASE_REF}).
Another model wrote this code. Do NOT modify files, commit or comment. Report only issues you can
show with evidence (file:line, a command and its output, or reproduction steps).
Deterministic precheck: ${PRECHECK_STATUS}
EOF
}

# --- prompts ---------------------------------------------------------------------------------
case "$MODE" in
  review)
    gh pr diff "$PR_NUMBER" >"$TMP_DIR/pr.diff"
    DIFF_BYTES="$(wc -c <"$TMP_DIR/pr.diff")"
    MAX_DIFF_BYTES=180000
    DIFF_NOTE=""
    if [ "$DIFF_BYTES" -gt "$MAX_DIFF_BYTES" ]; then
      head -c "$MAX_DIFF_BYTES" "$TMP_DIR/pr.diff" >"$TMP_DIR/pr-cut.diff" && mv "$TMP_DIR/pr-cut.diff" "$TMP_DIR/pr.diff"
      DIFF_NOTE="(truncated to ${MAX_DIFF_BYTES} of ${DIFF_BYTES} bytes)"
    fi
    {
      header
      cat <<'EOF'

Task: ONE code review of this PR using this checklist, in this order:
1. Correctness against the plan: does the diff meet every AC-NNN it claims? Edge cases, error handling.
2. Security: injection, path traversal, SSRF, authz on every endpoint, secrets in code or logs,
   unsafe deserialisation, dependency risk.
3. Tests that would actually fail if the code were broken: name any AC or code path whose tests
   would still pass with the implementation deleted or inverted.
4. Maintainability: only defects a future change would trip over (duplication, dead code,
   misleading names). Not style or taste.

Output: Markdown, at most one page (60 lines). Start with "# Review" and one verdict line
(APPROVE or REQUEST CHANGES), then one row per finding, most severe first:
| ID | Severity | Where | Problem and evidence | Fix |
IDs are REV-001, REV-002, ... Severity is Blocker, Major or Minor. No findings: say "No findings."

## plan.md
EOF
      plan_text
      printf '\n## make check (tail)\n```text\n'
      tail -n 40 "$PRECHECK_LOG"
      printf '%s\n\n## PR diff %s\n%s\n' '```' "$DIFF_NOTE" '```diff'
      cat "$TMP_DIR/pr.diff"
      echo '```'
    } >"$PROMPT_FILE"
    DEST="$RUN_DIR/review.md"
    ;;
  user-audit)
    {
      header
      cat <<EOF

Task: ONE user audit of the running preview at ${URL}.
1. Read plan.md and pick ONE realistic user persona for this app (who they are, what they want
   to get done, their device). State it in two lines.
2. As that user, drive the preview with Playwright (headless Chromium): do the tasks the plan
   says the app supports, on that user's device size. Use the keyboard where that user would.
   If \`npx playwright --version\` fails on the host, use the existing image instead, exactly:
     docker run --rm --network host --entrypoint node mcr.microsoft.com/playwright/mcp:latest -e '<script>'
   (or --entrypoint sh ... -c '<commands>'). Always --rm; never -v, --mount, --privileged or any
   other image; the guard refuses those. Playwright and Chromium are in the image (require
   "playwright" from /app/node_modules).
3. Run an axe-core check on every page you visit and report serious and critical violations.
   In the container: npm install --no-audit --no-fund axe-core into a temp folder, then inject
   axe.min.js with page.addScriptTag({ content }) and call axe.run().
Only ever open ${URL} and its pages: never a production port (808N / 908N).
4. Accept the code as it is. Judge only what the user experiences (broken or confusing flows,
   wrong results, errors, slow pages, accessibility), never code style.

Output: Markdown, at most one page (60 lines). Start with "# User audit" and the persona, then
at most the top 10 issues, most severe first:
| ID | Severity | Page / step | What the user experiences (reproduction steps, axe rule id) |
IDs are USR-001, ... Severity is Blocker, Major or Minor. Keep no screenshots or other files.

## plan.md
EOF
      plan_text
    } >"$PROMPT_FILE"
    DEST="$RUN_DIR/user-audit.md"
    ;;
  triage)
    {
      header
      cat <<'EOF'

Task: TRIAGE. Compare every finding in review.md and user-audit.md (and every human bug report
below) against plan.md, and label each one:
  FIX   - breaks an AC-NNN or REQ-NNN in plan.md, a security problem, possible data loss, or a
          Blocker/Major user-experience problem. Every human bug report is FIX.
  DEFER - real, but outside this plan's scope.
  DROP  - not in the plan, cosmetic, or a matter of taste.
Output exactly these three sections, one line per finding (no tables, nothing else):
## FIX
- <ID> — <what to fix, one line> (<AC/REQ id or "security" / "data loss" / "UX">)
## DEFER
- <ID> — <one line, written so it can go straight into a backlog>
## DROP
- <ID> — <one line> (<why dropped>)
Write "- none" under an empty section.
EOF
      echo; echo "## plan.md"; plan_text
      for f in review.md user-audit.md; do
        echo; echo "## $f"
        if [ -f "$RUN_DIR/$f" ]; then cat "$RUN_DIR/$f"; else echo "(not run)"; fi
      done
      if [ -n "$BUGS_PR" ]; then
        echo; echo "## Human bug reports (bug: comments on PR #$BUGS_PR, IDs HUM-NNN in order)"
        gh pr view "$BUGS_PR" --json comments --jq '.comments[] | select(.body | test("^\\s*bug:"; "i")) | "- " + (.body | gsub("\n"; " "))'
      fi
    } >"$PROMPT_FILE"
    DEST="$RUN_DIR/triage.md"
    ;;
esac

ENGINE_PROFILE=default
[ "$MODE" = user-audit ] && ENGINE_PROFILE="$PROFILE"
AUTHOR_ENGINE=agy
[ "$REVIEWER_ENGINE" = agy ] && AUTHOR_ENGINE=claude
LOOP_AUTHOR_ENGINE="$AUTHOR_ENGINE" LOOP_PHASE="$MODE" OUTPUT_FORMAT=text "$ENGINE_SH" "$REVIEWER_ENGINE" "$ENGINE_PROFILE" "$PROMPT_FILE" "$TIER" >"$OUT"
sed -i '/^```[a-z]*$/d' "$OUT"   # models often wrap the whole answer in a code fence

if [ "$MODE" != triage ]; then
  if [ "$(wc -l <"$OUT")" -gt "$PAGE_LINES" ]; then
    head -n "$PAGE_LINES" "$OUT" >"$DEST"
    echo "(cut to one page: $PAGE_LINES lines)" >>"$DEST"
  else
    cp "$OUT" "$DEST"
  fi
  echo "Wrote $DEST" >&2
  cat "$DEST"
  exit 0
fi

# --- triage: parse, BACKLOG.md, PR body ------------------------------------------------------
section() {  # section <FIX|DEFER|DROP>: the "- " lines of that section, without "- none"
  awk -v s="$1" '/^## /{on = ($2 == s); next} on && /^- / && !/^- *none *$/' "$OUT"
}
for s in FIX DEFER DROP; do
  grep -qE "^## $s *$" "$OUT" || { echo "Error: triage output has no '## $s' section; nothing written." >&2; cat "$OUT" >&2; exit 1; }
done
cp "$OUT" "$DEST"
FIX_N="$(section FIX | grep -c . || true)"
DEFER_N="$(section DEFER | grep -c . || true)"
DROP_N="$(section DROP | grep -c . || true)"

if [ "$DEFER_N" -gt 0 ]; then
  [ -f BACKLOG.md ] || printf '# Backlog\n\nReal issues deferred by triage (out of scope for the plan they were found in).\n\n' >BACKLOG.md
  while IFS= read -r line; do
    entry="$line (run ${RUN_ID}, PR #${PR_NUMBER})"
    grep -qF -- "${line}" BACKLOG.md || printf '%s\n' "$entry" >>BACKLOG.md
  done < <(section DEFER)
fi

BLOCK="$TMP_DIR/block.md"
{
  echo '<!-- loop:triage:start -->'
  echo '### Triage'
  if [ "$FIX_N" -gt 0 ]; then echo "FIX (must be fixed before Gate 1):"; section FIX; else echo "No FIX items."; fi
  echo
  echo "DEFER: ${DEFER_N} (added to BACKLOG.md) · DROP: ${DROP_N}"
  echo '<!-- loop:triage:end -->'
} >"$BLOCK"
BODY="$TMP_DIR/body.md"
jq -r '.body // ""' "$PR_META_JSON" | awk '/<!-- loop:triage:start -->/{skip=1} !skip{print} /<!-- loop:triage:end -->/{skip=0}' >"$BODY"
[ -s "$BODY" ] && echo >>"$BODY"
cat "$BLOCK" >>"$BODY"
gh pr edit "$PR_NUMBER" --body-file "$BODY" >/dev/null
echo "Wrote $DEST; updated PR #$PR_NUMBER body" >&2
echo "FIX=$FIX_N DEFER=$DEFER_N DROP=$DROP_N"
