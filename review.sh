#!/usr/bin/env bash
# Free cross-model PR review (general or tiered role-based) for private & public repos.
# Deterministic-first precondition: verifies `make test` passes BEFORE invoking any LLM reviewer.
# Usage:
#   loopkit/review.sh <PR-number>
#   loopkit/review.sh --role <role> [--tier high|fast] [--out <file>] [--no-comment] <PR-number>
# Roles:
#   High tier: senior-engineer | security | project-manager | general
#   Fast tier: ux | design-engineer | legal-compliance
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"

ROLE="general"
TIER_OVERRIDE=""
OUT_PATH=""
POST_COMMENT=1
PR_NUMBER=""

usage() {
  echo "Usage: $0 [--role <role>] [--tier high|fast] [--out <file>] [--no-comment] <PR-number>" >&2
  echo "Roles (high): senior-engineer | security | project-manager | general" >&2
  echo "Roles (fast): ux | design-engineer | legal-compliance" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --role)
      [ "$#" -lt 2 ] && usage
      ROLE="$2"
      shift 2
      ;;
    --tier)
      [ "$#" -lt 2 ] && usage
      TIER_OVERRIDE="$2"
      shift 2
      ;;
    --out)
      [ "$#" -lt 2 ] && usage
      OUT_PATH="$2"
      shift 2
      ;;
    --no-comment)
      POST_COMMENT=0
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      if [ -z "$PR_NUMBER" ]; then
        PR_NUMBER="$1"
        shift
      else
        usage
      fi
      ;;
  esac
done

if [ -z "$PR_NUMBER" ] || ! [[ "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
  usage
fi

default_tier_for_role() {
  case "$1" in
    general|senior-engineer|security|project-manager) echo "high" ;;
    ux|design-engineer|legal-compliance) echo "fast" ;;
    *) return 1 ;;
  esac
}

if ! ROLE_TIER="$(default_tier_for_role "$ROLE")"; then
  echo "Error: unknown role '$ROLE'" >&2
  usage
fi

REVIEW_TIER="${TIER_OVERRIDE:-$ROLE_TIER}"
case "$REVIEW_TIER" in
  high|fast) ;;
  *)
    echo "Error: tier must be 'high' or 'fast' (got '$REVIEW_TIER')" >&2
    exit 2
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_SH="$SCRIPT_DIR/engine.sh"
ROLES_REF="${REVIEW_ROLES_FILE:-$HOME/.gemini/config/skills/improvement-loop/references/review-roles.md}"

if [ ! -x "$ENGINE_SH" ]; then
  echo "Error: executable engine.sh not found at $ENGINE_SH" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PRECHECK_LOG="$TMP_DIR/precheck.txt"

# Deterministic-first precondition: NEVER invoke an LLM reviewer if deterministic tests/lint fail.
PRECHECK_STATUS="PASSED"
if [ -f Makefile ] && grep -qE '^test:' Makefile; then
  echo "Precondition: running 'make test' before invoking LLM reviewer..." >&2
  set +e
  make test >"$PRECHECK_LOG" 2>&1
  PRE_RC=$?
  set -e
  if [ "$PRE_RC" -ne 0 ]; then
    echo "ABORTED: 'make test' failed (exit $PRE_RC). Fix deterministic checks before running LLM review." >&2
    tail -n 60 "$PRECHECK_LOG" >&2
    exit "$PRE_RC"
  fi
  PRECHECK_STATUS="PASSED (make test exit 0)"
elif [ -f Makefile ] && grep -qE '^lint:' Makefile; then
  echo "Precondition: no 'test:' target; running 'make lint' before invoking LLM reviewer..." >&2
  set +e
  make lint >"$PRECHECK_LOG" 2>&1
  PRE_RC=$?
  set -e
  if [ "$PRE_RC" -ne 0 ]; then
    echo "ABORTED: 'make lint' failed (exit $PRE_RC). Fix deterministic checks before running LLM review." >&2
    tail -n 60 "$PRECHECK_LOG" >&2
    exit "$PRE_RC"
  fi
  PRECHECK_STATUS="PASSED (make lint exit 0)"
else
  echo "Error: no Makefile with 'test:' or 'lint:' target found in $(pwd); refusing to run unverified LLM review." >&2
  exit 1
fi

PR_META_JSON="$TMP_DIR/pr-meta.json"
DIFF_FILE="$TMP_DIR/pr.diff"
PROMPT_FILE="$TMP_DIR/review-prompt.md"
REVIEW_OUT="$TMP_DIR/review-out.txt"

gh pr view "$PR_NUMBER" --json number,title,body,headRefName,baseRefName,author,commits >"$PR_META_JSON"

PR_TITLE="$(jq -r '.title // ""' "$PR_META_JSON")"
HEAD_REF="$(jq -r '.headRefName // ""' "$PR_META_JSON")"
BASE_REF="$(jq -r '.baseRefName // "staging"' "$PR_META_JSON")"

detect_reviewer_engine() {
  if [ -n "${REVIEW_ENGINE:-}" ]; then
    echo "$REVIEW_ENGINE"
    return
  fi

  local signals
  signals="$(jq -r '[.headRefName, .title, .body, (.commits[]?.messageHeadline // ""), (.commits[]?.messageBody // "")] | join("\n")' "$PR_META_JSON")"

  if [[ "$HEAD_REF" == agy/* ]] || printf '%s\n' "$signals" | grep -qiE 'antigravity|co-authored-by:.*(gemini|antigravity)|^agy/'; then
    echo "claude"
  elif [[ "$HEAD_REF" == claude/* ]] || printf '%s\n' "$signals" | grep -qiE 'claude code|co-authored-by:.*claude|^claude/'; then
    echo "agy"
  else
    echo "agy"
  fi
}

REVIEWER_ENGINE="$(detect_reviewer_engine)"
echo "Cross-model review [${ROLE}, tier=${REVIEW_TIER}] for PR #${PR_NUMBER} (${HEAD_REF} -> ${BASE_REF}) using: ${REVIEWER_ENGINE}" >&2

gh pr diff "$PR_NUMBER" >"$DIFF_FILE"
DIFF_BYTES="$(wc -c <"$DIFF_FILE")"
MAX_DIFF_BYTES=180000
DIFF_NOTE=""
if [ "$DIFF_BYTES" -gt "$MAX_DIFF_BYTES" ]; then
  head -c "$MAX_DIFF_BYTES" "$DIFF_FILE" >"$TMP_DIR/pr-truncated.diff"
  mv "$TMP_DIR/pr-truncated.diff" "$DIFF_FILE"
  DIFF_NOTE="(Diff truncated to ${MAX_DIFF_BYTES} bytes out of ${DIFF_BYTES} bytes.)"
fi

{
  cat <<EOF
You are performing an independent, read-only cross-model review on Pull Request #${PR_NUMBER}.
- Role: ${ROLE} (tier: ${REVIEW_TIER})
- Title: ${PR_TITLE}
- Branch: ${HEAD_REF} -> ${BASE_REF}
- Deterministic precheck: ${PRECHECK_STATUS}
- Rule: Do NOT modify files or fix issues. Report only evidence-backed findings.

Output format:
Return a JSON object matching the improvement-loop findings schema:
{
  "role": "${ROLE}",
  "tier": "${REVIEW_TIER}",
  "verdict": "APPROVE | REQUEST CHANGES | COMMENT",
  "summary": {"blocker": 0, "major": 0, "minor": 0, "needs_human": 0},
  "findings": [
    {
      "id": "REV-001",
      "source": "review:${ROLE}",
      "severity": "Blocker | Major | Minor",
      "evidence": "file:line + concrete observation or command output",
      "fix": "specific minimal remediation",
      "acceptance": "verifiable check proving the fix"
    }
  ]
}
EOF

  if [ "$ROLE" != "general" ] && [ -f "$ROLES_REF" ]; then
    echo ""
    echo "## Role Checklist Reference"
    awk -v role="$ROLE" '
      BEGIN { show=0 }
      /^## / { show = (index(tolower($0), role) > 0) }
      show { print }
    ' "$ROLES_REF"
  fi

  if [ "$ROLE" = "design-engineer" ] && [ -f DESIGN.md ]; then
    echo ""
    echo "## DESIGN.md"
    cat DESIGN.md
  fi

  if [ "$ROLE" = "project-manager" ]; then
    if [ -f plan.md ]; then
      echo ""
      echo "## plan.md"
      cat plan.md
    fi
    if [ -f spec.md ]; then
      echo ""
      echo "## spec.md"
      cat spec.md
    fi
  fi

  cat <<EOF

## Deterministic precheck summary (${PRECHECK_STATUS})
\`\`\`text
EOF
  tail -n 60 "$PRECHECK_LOG"
  cat <<EOF
\`\`\`

## PR Diff ${DIFF_NOTE}
\`\`\`diff
EOF
  cat "$DIFF_FILE"
  echo '```'
} >"$PROMPT_FILE"

LOOP_PHASE="review:${ROLE}" OUTPUT_FORMAT=text "$ENGINE_SH" "$REVIEWER_ENGINE" default "$PROMPT_FILE" "$REVIEW_TIER" >"$REVIEW_OUT"

if [ -n "$OUT_PATH" ]; then
  mkdir -p "$(dirname "$OUT_PATH")"
  cp "$REVIEW_OUT" "$OUT_PATH"
fi

if [ "$POST_COMMENT" -eq 1 ]; then
  COMMENT_FILE="$TMP_DIR/comment.md"
  {
    # shellcheck disable=SC2016
    printf '### Cross-Model Review (`%s` — role: `%s`, tier: `%s`)\n\n' "$REVIEWER_ENGINE" "$ROLE" "$REVIEW_TIER"
    printf '_Precheck: %s_\n\n' "$PRECHECK_STATUS"
    cat "$REVIEW_OUT"
  } >"$COMMENT_FILE"
  gh pr comment "$PR_NUMBER" --body-file "$COMMENT_FILE"
  echo "Posted cross-model review [${ROLE}, tier=${REVIEW_TIER}] comment to PR #${PR_NUMBER}." >&2
else
  cat "$REVIEW_OUT"
fi
