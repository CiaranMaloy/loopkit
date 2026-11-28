# Project Scaffold Templates

Reusable scaffolding for projects onboarded onto the 3-gate `improvement-loop` (`Preview` -> `Staging` -> `Production`).

---

## 1. `Makefile` (from `$HOME/work/loopkit/Makefile.template`)

```makefile
SHELL := /usr/bin/env bash
LOOPKIT ?= $(HOME)/work/loopkit
# Tools installed with `uv tool install` / release binaries live in ~/.local/bin.
export PATH := $(PATH):$(HOME)/.local/bin
# Semgrep rules: one fixed, named registry ruleset (never --config auto, which picks rules
# from the files it detects). Point at a local rules file to pin exact rule versions or run offline.
SEMGREP_CONFIG ?= p/default

PY_FILES := $(shell git ls-files --cached --others --exclude-standard -- '*.py' 2>/dev/null)
PY_SRC := $(filter-out tests/% golden/%,$(PY_FILES))

.PHONY: lint audit test check golden noqa-count

# Gate 1a: static analysis, formatting, strict types, duplicate code, security & secrets.
# `pre-commit run --all-files` runs .pre-commit-config.yaml (from
# $(LOOPKIT)/pre-commit-config.yaml.template): ruff, ruff format --check, mypy --strict,
# shellcheck, hadolint and gitleaks on every tracked file (git add new files first).
# The loopkit pre-push hook runs `make lint` before every push.
# Checks that do not apply (no Python source) are skipped, never faked.
lint:
	pre-commit run --all-files --show-diff-on-failure
	@if [ -n "$(PY_SRC)" ]; then pylint --disable=all --enable=duplicate-code --min-similarity-lines=8 --fail-under=10 $(PY_SRC); else echo "pylint duplicate-code: no Python source files"; fi
	bandit -q -r . -x ./.venv,./tests,./golden
	semgrep scan --config $(SEMGREP_CONFIG) --error --metrics=off --quiet --exclude=.venv

# Dependency audit of what the project declares (not of the tool environment).
audit:
	@if [ -f requirements.txt ]; then pip-audit -r requirements.txt; \
	elif grep -q '^\[project\]' pyproject.toml 2>/dev/null; then pip-audit .; \
	else echo "pip-audit: no declared runtime dependencies (requirements.txt or [project])"; fi

golden:
	$(LOOPKIT)/golden.sh golden

noqa-count:
	$(LOOPKIT)/noqa-count.sh

# Gate 1b: full verification (lint + unit tests + dependency audit + noqa budget + golden set)
test: lint
	pytest
	$(MAKE) audit
	$(MAKE) noqa-count
	$(MAKE) golden

# What CI runs: the required GitHub status check is the job named `check`, which runs
# `make check`. `make test` already starts with `make lint`, so check is lint then tests.
check: test
```

*(Copy it as-is: checks that do not apply — no `Dockerfile`, no shell scripts, no declared dependencies — print a skip line instead of failing. Set `SEMGREP_CONFIG` to a local rules file to run offline.)*

---

## 2. `compose.staging.yaml` (Isolated Staging Override)

Staging runs next to production in the same Docker (the `openclaw-ciaran` VM, `10.77.0.10`, for `claw-hello`), so it must override **everything** that could collide with production: container name, image tag, port and data folder. Uses Docker Compose `!override` (never sharing production's data):

```yaml
services:
  claw-hello:                       # same service name as compose.yaml
    image: claw-hello:staging       # never production's claw-hello:latest
    container_name: claw-hello-staging
    ports: !override
      - "8281:8080"                 # 828N; reachable at 10.77.0.10:828N for tailscale serve
    volumes: !override
      - /srv/apps/claw-hello-staging/data:/data
    restart: unless-stopped
```

Run only by the `deploy-staging` workflow (Section 3), inside the VM:
```bash
docker compose -f compose.yaml -f compose.staging.yaml -p "<app>-staging" up -d --build --remove-orphans
```

A host Preview follows the same pattern as its own Compose project with a `compose.preview.yaml` override (`docker compose -f compose.yaml -f compose.preview.yaml -p "<app>-preview" up -d`; the guard refuses `up` for a `-preview`/`-staging` project without its override), bound to `127.0.0.1:818N` with ephemeral data and its own container name and image tag. **Production is not run from this scaffold:** it stays in its existing deployment (for `claw-hello`, `deploy.yml` on the `homeserver-deploy` runner in the `openclaw-ciaran` VM, project `-p claw-hello`), and agents never run `docker compose` against it. No two environments ever share a container name, image tag or data folder.

---

## 3. `.github/workflows/deploy-staging.yml` (Outline — Human-Owned)

```yaml
name: deploy-staging
on:
  push:
    branches: [staging]
permissions:
  contents: read
concurrency:
  group: deploy-staging
  cancel-in-progress: false
jobs:
  deploy:
    # Same runner as production (inside the openclaw-ciaran VM, 10.77.0.10); the runner itself is not changed.
    runs-on: [self-hosted, homeserver-deploy]
    steps:
      - uses: actions/checkout@v5
      - name: Prepare isolated staging data dir and secrets
        run: |
          app="/srv/apps/${{ github.event.repository.name }}-staging"
          mkdir -p "$app/data"
          if [ -f "$app/.env" ]; then cp "$app/.env" .env; fi
      - name: Build and deploy staging container
        run: |
          docker compose -f compose.yaml -f compose.staging.yaml \
            -p "${{ github.event.repository.name }}-staging" \
            up -d --build --remove-orphans
      - name: Verify staging health
        run: curl -fsS --retry 5 --retry-delay 2 http://127.0.0.1:828N/health
```

---

## 4. `golden/` Folder Layout (5–20 Human-Agreed Real Cases, Sized to the App)

```text
golden/
├── README.md          # Documents case provenance & human approval date
├── cases/
│   ├── 01-case.json   # Real input + expected output
│   ├── 02-case.json
│   └── ...            # 5–20 real cases, sized to the app, agreed by human in Phase 1
└── test_golden.py     # Pytest harness executed by `loopkit/golden.sh golden`
```

Alternatively, provide an executable `golden/run.sh` — `loopkit/golden.sh` automatically runs `golden/run.sh` if present, otherwise runs `pytest -q golden/`.

---

## 5. `tailscale serve` Port-Mapping Pattern (Human-Applied on Host)

Each project gets slot `N` (e.g., `1=claw-hello`, `2=cook-book`, `3=calling-card`, `4=<next-app>`). All endpoints are tailnet-only HTTPS (never `tailscale funnel`). Routes are created by the human only; agents never run `tailscale serve` (the hook blocks it).

**Existing routes are never changed or replaced.** Check first with `tailscale serve status`. On 2026-11-27, `claw-hello` already had `:9081 -> http://10.77.0.10:8081` (production in the `openclaw-ciaran` VM) and `:9181 -> http://10.77.0.10:8181`; those stay as they are.

| Role | Branch | Target | Tailnet HTTPS Port | Who / how |
|---|---|---|---|---|
| Production | `main` | Existing deployment (`claw-hello`: `http://10.77.0.10:808N`) | `908N` | Existing route, unchanged. Moving it is the human's separate migration. |
| Staging | `staging` | Same place as production (`claw-hello`: `http://10.77.0.10:828N`) | `928N` | Human: `sudo tailscale serve --bg --https=928N http://10.77.0.10:828N` |
| Preview | feature | Existing preview route, or a host preview at `http://localhost:818N` | `918N` | Human, only if `918N` is free: `sudo tailscale serve --bg --https=918N http://localhost:818N` |

Add every production URL to `$HOME/work/loopkit/live-urls.conf` so `check-live.sh` watches it.

---

## 6. `.gitignore` and `BACKLOG.md`

Run output never reaches git. Add to the repo's `.gitignore` (in the onboarding PR):
```gitignore
# improvement-loop run output (.loop/runs/<run-id>/, traces, checkpoints)
.loop/
```
`BACKLOG.md` at the repo root is created by `loopkit/review.sh --triage` the first time a finding is deferred, and is committed with the feature PR (one line per deferred finding).
