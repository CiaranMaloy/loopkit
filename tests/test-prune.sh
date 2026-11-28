#!/usr/bin/env bash
# Tests for prune.sh: keeps the last 3 runs and the last 2 dated audit folders, deletes older
# ones, never touches anything else, and engine.sh runs it first.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

PRUNE="$LOOPKIT_DIR/prune.sh"
cd "$T" || exit 1
export LOOP_RUNS_DIR="$T/.loop/runs" LOOPKIT_AUDIT_DIR="$T/audit"
mkruns() {
  rm -rf "$LOOP_RUNS_DIR"; mkdir -p "$LOOP_RUNS_DIR"
  local i=0 r
  for r in "$@"; do  # oldest first
    i=$((i + 1)); mkdir -p "$LOOP_RUNS_DIR/$r"; echo x >"$LOOP_RUNS_DIR/$r/plan.md"
    touch -d "2026-11-0$i 12:00" "$LOOP_RUNS_DIR/$r"
  done
}
have() { [ -e "$1" ] && ok "kept $(basename "$1")" || bad "deleted $(basename "$1")"; }
gone() { [ ! -e "$1" ] && ok "deleted $(basename "$1")" || bad "kept $(basename "$1")"; }

echo "== runs: keep the newest 3 by modification time"
mkruns r1 r2 r3 r4 r5
echo keep >"$LOOP_RUNS_DIR/notes.txt"
"$PRUNE" >"$T/out"; expect_rc 0 $? "prune runs"
gone "$LOOP_RUNS_DIR/r1"; gone "$LOOP_RUNS_DIR/r2"
have "$LOOP_RUNS_DIR/r3"; have "$LOOP_RUNS_DIR/r4"; have "$LOOP_RUNS_DIR/r5"
have "$LOOP_RUNS_DIR/notes.txt"
expect_contains "$(cat "$T/out")" "deleted $LOOP_RUNS_DIR/r1" "reports what it deleted"

echo "== the current run is never deleted"
mkruns cur r2 r3 r4 r5
LOOP_RUN_ID=cur "$PRUNE" >/dev/null
have "$LOOP_RUNS_DIR/cur"; gone "$LOOP_RUNS_DIR/r2"; have "$LOOP_RUNS_DIR/r3"

echo "== a symlinked run is not followed"
mkruns r1 r2 r3
mkdir -p "$T/precious" && echo x >"$T/precious/f"
ln -s "$T/precious" "$LOOP_RUNS_DIR/zlink"
"$PRUNE" >/dev/null
have "$T/precious/f"

echo "== audit folders: keep the last 2 dated folders, ignore everything else"
mkdir -p "$LOOPKIT_AUDIT_DIR"/{2026-11-26,2026-11-27,2026-11-28,2026-10-01,misc}
echo x >"$LOOPKIT_AUDIT_DIR/README.md"
"$PRUNE" >/dev/null
gone "$LOOPKIT_AUDIT_DIR/2026-10-01"; gone "$LOOPKIT_AUDIT_DIR/2026-11-26"
have "$LOOPKIT_AUDIT_DIR/2026-11-27"; have "$LOOPKIT_AUDIT_DIR/2026-11-28"
have "$LOOPKIT_AUDIT_DIR/misc"; have "$LOOPKIT_AUDIT_DIR/README.md"

echo "== dry run deletes nothing; missing folders are fine; bad counts rejected"
mkruns r1 r2 r3 r4
out="$("$PRUNE" --dry-run)"
expect_contains "$out" "would delete $LOOP_RUNS_DIR/r1" "dry run lists r1"
have "$LOOP_RUNS_DIR/r1"
LOOP_RUNS_DIR="$T/none" LOOPKIT_AUDIT_DIR="$T/none2" "$PRUNE" >/dev/null; expect_rc 0 $? "no folders: nothing to do"
LOOP_KEEP_RUNS=0 "$PRUNE" >/dev/null 2>&1; expect_rc 2 $? "keep count 0 rejected"
"$PRUNE" --all >/dev/null 2>&1; expect_rc 2 $? "unknown option rejected"

echo "== engine.sh prunes at the start of every run"
mkruns r1 r2 r3 r4
stub claude 'echo ok'
echo hi >"$T/p.md"
LOOP_LOG_DIR="$T/logs" "$LOOPKIT_DIR/engine.sh" claude default "$T/p.md" fast >/dev/null 2>&1; expect_rc 0 $? "engine runs"
gone "$LOOP_RUNS_DIR/r1"; have "$LOOP_RUNS_DIR/r4"
stub claude 'echo ok'
printf '#!/bin/sh\nexit 1\n' >"$STUB/find" && chmod +x "$STUB/find"
LOOP_LOG_DIR="$T/logs" "$LOOPKIT_DIR/engine.sh" claude default "$T/p.md" fast >/dev/null 2>&1; expect_rc 0 $? "a prune failure never stops the model call"
rm -f "$STUB/find"

finish
