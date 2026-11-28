# Independent Cross-Model Review Roles

Run every role below via `loopkit/review.sh --role <role> <PR>` in its **own fresh session** using the **opposite engine** to the PR author (`agy` if Claude wrote the PR; `claude` if `agy` wrote the PR). Reviewers must never see each other's output and must never edit code.

## Precondition: Deterministic Checks First

`loopkit/review.sh` verifies `make test` passes **before** invoking any LLM reviewer, exiting early on failure so LLM tokens are never spent reviewing code that fails deterministic checks (`ruff`, `mypy --strict`, `bandit`, `semgrep`, `gitleaks`, `pytest`). `axe-core` accessibility checks run in Phase 4 (synthetic users), not in this precheck.

## Model Tiers (`loopkit/engine.sh ... [high|fast]`)

| Tier | `claude` Default (`CLAUDE_*_MODEL`) | `agy` Default (`AGY_*_MODEL`) | Assigned Review Roles |
|---|---|---|---|
| **`high`** | `opus` | `gemini-4-neon-high` | `senior-engineer`, `security`, `project-manager` |
| **`fast`** | `sonnet` | `gemini-3.8-flash-medium` | `ux`, `design-engineer`, `legal-compliance` |

`loopkit/review.sh --role <role>` selects the role's tier automatically (overridable via `--tier high|fast`).

## Shared Output Contract (All 6 Roles)

Every role must output JSON matching [findings-format.md](./findings-format.md):

```json
{
  "role": "<role-slug>",
  "tier": "high | fast",
  "verdict": "APPROVE | REQUEST CHANGES | COMMENT",
  "summary": { "blocker": 0, "major": 0, "minor": 0, "needs_human": 0 },
  "findings": [
    {
      "id": "REV-001",
      "source": "review:<role-slug>",
      "severity": "Blocker | Major | Minor",
      "evidence": "file:line + concrete defect or tool output",
      "fix": "specific minimal remediation",
      "acceptance": "objective check proving resolution"
    }
  ]
}
```

---

## 1. Senior Software Engineer (`senior-engineer`) — **Tier: `high`**
- **Context received:** PR diff + passing `make test` summary only (no other reviews).
- **Checklist:**
  - Correctness, edge cases, null/empty/boundary handling, race conditions, error propagation
  - Test coverage for every new code path and failure mode (tests written against behavior, not mocks of internals)
  - Type safety (`mypy --strict`, no `Any` leaks or unsafe casts)
  - Simplicity, modularity, duplicate-code avoidance, resource cleanup (file handles, DB connections, timeouts)
  - Backwards compatibility and safe data/schema migrations

---

## 2. Security (`security`) — **Tier: `high`**
- **Context received:** PR diff + the passing `make test` summary from `review.sh`. `make test` has already run Semgrep with the fixed, named ruleset from `Makefile.template` (`semgrep scan --config $(SEMGREP_CONFIG)`, default `p/default`; never `--config auto`, which changes with the files it detects) and `gitleaks`, so both passed before the reviewer starts.
- **Checklist (OWASP ASVS):**
  - Input validation & output encoding (XSS, SQLi, command injection, path traversal, SSRF, template injection)
  - Authentication, session cookies (`HttpOnly`, `Secure`, `SameSite`), CSRF protection, authorization on every endpoint
  - Secrets handling (no hardcoded tokens, no secrets logged/echoed/returned in error traces)
  - Dependency & container hardening (`pip-audit`, non-root Dockerfile user, minimal base image, pinned tags)
  - Isolation boundaries (no shared prod/staging/preview data paths; untrusted browsers on internal networks)

---

## 3. UX (`ux`) — **Tier: `fast`**
- **Context received:** PR diff + passing `make test` summary (and Preview screenshot links if attached to PR).
- **Checklist:**
  - Clear user flows, empty states, loading states, and actionable error messages (never raw stack traces)
  - Keyboard accessibility (focus order, visible focus rings, no keyboard traps, Esc closes modals)
  - Semantic HTML & ARIA labels for screen readers (`button` vs clickable `div`, form `<label>` associations)
  - Mobile & small-viewport usability (`320px`, `375px` — no horizontal overflow, adequate touch targets)
  - Resilience under slow networks or interrupted actions (no duplicate submits, preserved form input on error)

---

## 4. Design Engineer (`design-engineer`) — **Tier: `fast`**
- **Context received:** PR diff + passing `make test` summary + **`DESIGN.md`**.
- **Checklist:**
  - Visual fidelity to `DESIGN.md` (typography, spacing scale, color tokens, hierarchy, motion rules)
  - Contrast ratios (WCAG AA >= 4.5:1 body text, >= 3:1 large text/UI controls)
  - Responsive layout consistency across desktop and mobile breakpoints
  - CSS hygiene (tokens/variables reused rather than magic numbers; no broken dark/light mode or layout shifts)
  - Interactive states (`hover`, `focus-visible`, `active`, `disabled`) implemented cleanly

---

## 5. Project Manager (`project-manager`) — **Tier: `high`**
- **Context received:** PR diff + passing `make test` summary + **`plan.md`** + **`spec.md`**.
- **Checklist:**
  - Every targeted `REQ-NNN` and `AC-NNN` in `spec.md` is actually satisfied by the diff
  - Scope discipline: flag unrequested features, gold-plating, or silent omissions
  - Build-vs-buy alignment: flag home-built implementations where `plan.md` specifies a managed service/library
  - Rollout & operational readiness (migrations, env vars documented without values, health endpoint intact)
  - Any domain assumption that was guessed instead of flagged `needs-human`

---

## 6. Legal / Compliance (`legal-compliance`) — **Tier: `fast`**
- **Context received:** PR diff + passing `make test` summary (plus any licence/attribution files touched).
- **Checklist:**
  - Copyright & third-party content/images: verify provenance and required attribution (e.g., CC BY-SA links, public-domain headers)
  - Software dependency licences compatible with commercial/project goals
  - Privacy & data protection: consent required before storing personal or health/dietary/allergy data; minimal data collection; clear deletion path
  - Allergy, dietary, nutrition, and safety disclaimers: accurate, visible, and never fabricated or overstated
  - `robots.txt`, Terms of Service, and scraping compliance for any external data fetch
