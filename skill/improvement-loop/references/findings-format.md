# Run Output, Triage & Checkpoint Formats

Each run writes **at most 4 files**, all in `.loop/runs/<run-id>/` (gitignored, pruned by `loopkit/prune.sh` to the last 3 runs). Nothing else is written per run: no screenshots, no JSON summaries, no per-iteration folders. A re-run overwrites its file.

| File | Written by | Limit | Committed? |
|---|---|---|---|
| `plan.md` | the planning engine (Phase 1) | — | Yes, at the repo root in the plan PR |
| `review.md` | `loopkit/review.sh --run <id> <PR>` (other engine) | 1 page | No |
| `user-audit.md` | `loopkit/review.sh --user-audit --url <preview> --run <id> <PR>` (other engine) | 1 page, top 10 issues | No |
| `triage.md` | `loopkit/review.sh --triage --run <id> <PR>` (other engine) | one line per finding | No; its FIX list goes into the PR body |

`review.sh` cuts `review.md` and `user-audit.md` to one page (`PAGE_LINES`, default 60).

---

## 1. `plan.md`
```markdown
# Plan: <feature>
Goal: <one paragraph>. Out of scope: <list>.

## Requirements
- REQ-001 — <requirement>
  - AC-001 — <checkable acceptance criterion>

## Tasks (one task per PR into staging)
- T1 — <task> — engine: claude — covers AC-001
```

## 2. `review.md` and `user-audit.md`
```markdown
# Review
REQUEST CHANGES
| ID | Severity | Where | Problem and evidence | Fix |
|---|---|---|---|---|
| REV-001 | Major | app.py:142 | total ignores discounts; `test_total` still passes with the discount line deleted | apply discount before tax; test with a 10% case |
```
```markdown
# User audit
Persona: Sam, home cook on a 375px phone, wants to scale a recipe for 6.
| ID | Severity | Page / step | What the user experiences |
|---|---|---|---|
| USR-001 | Major | /recipe/3, step 2 | Tab never reaches "Scale"; axe `button-name` on the +/- icons |
```
IDs: `REV-NNN` (review), `USR-NNN` (user audit), `HUM-NNN` (a human `bug:` comment). Severity: `Blocker` | `Major` | `Minor`. Every row needs evidence (`file:line`, a command and its output, or reproduction steps).

## 3. `triage.md`
Exactly three sections, one line per finding:
```markdown
## FIX
- REV-001 — total ignores discounts (AC-002)
## DEFER
- USR-005 — add CSV export
## DROP
- REV-003 — rename helper (taste)
```
| Label | When |
|---|---|
| `FIX` | Breaks an `AC-NNN` / `REQ-NNN`, a security problem, possible data loss, or a Blocker/Major UX problem. Every `HUM-NNN` is FIX. |
| `DEFER` | Real but out of the plan's scope. `review.sh` appends the line to `BACKLOG.md` (once). |
| `DROP` | Not in the plan, cosmetic, or taste. |

An empty section holds `- none`. Gate 1 passes only when `## FIX` holds no items.

## 4. PR body block
`review.sh --triage` replaces this block in the PR body (the author's text is kept):
```markdown
<!-- loop:triage:start -->
### Triage
FIX (must be fixed before Gate 1):
- REV-001 — total ignores discounts (AC-002)

DEFER: 1 (added to BACKLOG.md) · DROP: 1
<!-- loop:triage:end -->
```

## 5. `BACKLOG.md` (repo root, committed with the feature PR)
```markdown
# Backlog
- USR-005 — add CSV export (run cook-book-004, PR #31)
```

## 6. Checkpoint (`.loop/state/<run-id>.json`)
Written and read with `loopkit/checkpoint.sh`:
```json
{
  "run_id": "cook-book-004",
  "phase": "triage",
  "iteration": 1,
  "branch": "claude/scale-recipe",
  "last_commit": "60b698f",
  "updated_at": "2026-11-28T15:30:00Z",
  "summaries": [".loop/runs/cook-book-004/triage.md"]
}
```
```bash
"$HOME/work/loopkit/checkpoint.sh" write "$RUN_ID" triage 1 ".loop/runs/$RUN_ID/triage.md"
"$HOME/work/loopkit/checkpoint.sh" resume "$RUN_ID"   # <phase> <iteration> <branch> <last_commit>
```
Phase names in order: `plan`, `build`, `review`, `user-audit`, `triage`, `fix`, `gate-1`, `gate-2-3` (waiting on the `staging` -> `main` PR, which is the human's approval), `release` (after the human merges: production health verified).
