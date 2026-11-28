#!/usr/bin/env bash
# Runs the repository's golden/ regression suite (5-20 human-agreed real cases, sized to the app).
# Usage: loopkit/golden.sh [golden-dir]
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin"
GOLDEN_DIR="${1:-golden}"

if [ ! -d "$GOLDEN_DIR" ]; then
  echo "Error: golden directory not found at '$GOLDEN_DIR'." >&2
  echo "Create '$GOLDEN_DIR/' with 5-20 human-agreed cases (sized to the app) and either golden/run.sh or golden/test_golden.py." >&2
  exit 1
fi

if [ -x "$GOLDEN_DIR/run.sh" ]; then
  exec "$GOLDEN_DIR/run.sh"
fi

if find "$GOLDEN_DIR" -maxdepth 2 -name 'test_*.py' -print -quit | grep -q .; then
  if command -v pytest >/dev/null 2>&1; then
    exec pytest -q "$GOLDEN_DIR"
  else
    exec python3 -m unittest discover -s "$GOLDEN_DIR" -v
  fi
fi

if [ -n "${GOLDEN_RUNNER:-}" ]; then
  read -r -a RUNNER_ARGS <<<"$GOLDEN_RUNNER"
  exec "${RUNNER_ARGS[@]}" "$GOLDEN_DIR"
fi

echo "Error: no executable '$GOLDEN_DIR/run.sh' or 'test_*.py' found in '$GOLDEN_DIR'." >&2
exit 1
