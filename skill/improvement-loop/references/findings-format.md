# Findings, Summary & Checkpoint Formats

All findings from PR review roles, synthetic-user studies, plan audits, and human `bug:` feedback use one shared schema so Phase 5 (Shared Fix Loop) and Gate 1 can consume them uniformly.

---

## 1. Unified Finding Schema

### JSON representation (used by `review.sh` and machine pipelines)
```json
{
  "id": "REV-001",
  "source": "review:security",
  "severity": "Blocker",
  "evidence": "app.py:142 — SQL query interpolates user_id directly into f-string; semgrep rule python.lang.security.audit.formatted-sql-query triggered.",
  "fix": "Use parameterized query cursor.execute('SELECT * FROM items WHERE user_id = ?', (user_id,)).",
  "acceptance": "Unit test passes with payload `' OR 1=1 --` returning 0 rows and semgrep reports 0 findings."
}
```

### Field definitions
| Field | Allowed Values / Format |
|---|---|
| `id` | Stable prefix + 3-digit sequence: `REV-NNN` (PR review), `USR-NNN` (synthetic user), `AUD-NNN` (plan audit), `HUM-NNN` (human `bug:` comment) |
| `source` | `user:<persona>` \| `review:<role>` \| `audit` \| `human` |
| `severity` | `Blocker` \| `Major` \| `Minor` |
| `evidence` | Concrete proof required: `file:line`, reproduction command/steps, screenshot path, record ID, or tool log line. Opinions without evidence are invalid. |
| `fix` | Minimal, concrete remediation instruction. |
| `acceptance` | Objective, testable condition proving the finding is resolved. |

### Markdown table representation (`findings.md`)
```markdown
| ID | Source | Severity | Evidence | Fix | Acceptance |
|---|---|---|---|---|---|
| USR-001 | user:keyboard-only | Major | Preview :8182 `/settings`: pressing Tab skips Save button (`usability-study/iter-1/tab-skip.png`) | Replace `<div onclick>` with native `<button type="submit">` | Playwright keyboard test reaches and activates Save with Tab+Enter |
```

---

## 2. `summary.json` Schema

Required in `usability-study/iter-N/summary.json`, `plan-audit/iter-N/summary.json`, and optional in `human-feedback/iter-N/summary.json`:

```json
{
  "blocker": 0,
  "major": 0,
  "minor": 2,
  "needs_human": 0
}
```

Gate 1 checks both latest `summary.json` files directly via `jq`:
```bash
jq -e '(.blocker + .major) == 0' usability-study/iter-*/summary.json
jq -e '(.blocker + .major) == 0' plan-audit/iter-*/summary.json
```

---

## 3. Iteration 2+ Continuity Block

On iteration `N >= 2`, every `findings.md` (study, review, or audit) **must** begin with a continuity block accounting for every finding from iteration `N - 1`:

```markdown
## Previous items (from iter-1)
- `USR-001` — **FIXED**: Verified Tab reaches Save button (`iter-2/tab-ok.png`).
- `USR-002` — **STILL OPEN**: Mobile header still overflows at 320px (`iter-2/mobile-320.png`).
- `REV-004` — **REGRESSED**: Rate-limiter unit test removed in commit `a1b2c3d`.
```

Valid statuses: `FIXED` | `STILL OPEN` | `REGRESSED`. Any `STILL OPEN` or `REGRESSED` Blocker/Major item must still be counted in `summary.json`.

---

## 4. Checkpoint Schema (`loop-state/<run-id>.json`)

Written and read via `loopkit/checkpoint.sh`:

```json
{
  "run_id": "20261127-feature-ratings",
  "phase": "review",
  "iteration": 1,
  "branch": "agy/feature-ratings",
  "last_commit": "60b698f",
  "updated_at": "2026-11-27T15:30:00Z",
  "summaries": [
    "usability-study/iter-1/summary.json",
    "plan-audit/iter-1/summary.json"
  ]
}
```

### Checkpoint commands
```bash
# Record end of phase
"$HOME/work/loopkit/checkpoint.sh" write "$RUN_ID" review 1 usability-study/iter-1/summary.json

# Inspect full JSON checkpoint
"$HOME/work/loopkit/checkpoint.sh" read "$RUN_ID"

# Resume: prints tab-separated <phase> <iteration> <branch> <last_commit>
"$HOME/work/loopkit/checkpoint.sh" resume "$RUN_ID"
```

Standard phase names (in order): `spec-plan`, `build`, `review`, `synthetic-users`, `fix-loop`, `plan-audit`, `gate-1`, `gate-2-3` (waiting on the `staging` -> `main` PR, which is the human's approval), `release` (after the human merges: production health verified).
