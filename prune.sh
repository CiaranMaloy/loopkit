#!/usr/bin/env bash
# Keeps loop output small: the last 3 runs in .loop/runs (newest by modification time; the
# current LOOP_RUN_ID is always kept) and the last 2 dated folders (YYYY-MM-DD) in
# ~/work/loopkit-audit. Older ones are deleted. Only directories directly inside those two
# folders are ever removed; anything else there is left alone. engine.sh runs this first.
# Usage: loopkit/prune.sh [--dry-run]
# Env:   LOOP_RUNS_DIR (default .loop/runs), LOOP_KEEP_RUNS (3),
#        LOOPKIT_AUDIT_DIR (default $HOME/work/loopkit-audit), LOOP_KEEP_AUDITS (2), LOOP_RUN_ID.
set -euo pipefail

DRY=0
case "${1:-}" in
  --dry-run) DRY=1 ;;
  '') ;;
  *) echo "Usage: $0 [--dry-run]" >&2; exit 2 ;;
esac
RUNS="${LOOP_RUNS_DIR:-.loop/runs}"
AUDITS="${LOOPKIT_AUDIT_DIR:-$HOME/work/loopkit-audit}"
KEEP_RUNS="${LOOP_KEEP_RUNS:-3}"
KEEP_AUDITS="${LOOP_KEEP_AUDITS:-2}"
for n in "$KEEP_RUNS" "$KEEP_AUDITS"; do
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || { echo "Error: keep counts must be >= 1 (got '$n')" >&2; exit 2; }
done

remove() {  # remove <parent> <dir-name>
  local d="$1/$2"
  [ -n "$2" ] && [[ "$2" != */* ]] && [ "$2" != . ] && [ "$2" != .. ] && [ -d "$d" ] && [ ! -L "$d" ] || return 0
  if [ "$DRY" -eq 1 ]; then echo "would delete $d"; else rm -rf --one-file-system -- "$d" && echo "deleted $d"; fi
}

if [ -d "$RUNS" ]; then
  i=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ "$name" = "${LOOP_RUN_ID:-}" ] && continue
    i=$((i + 1))
    [ "$i" -gt "$KEEP_RUNS" ] && remove "$RUNS" "$name"
  done < <(find "$RUNS" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' | sort -rn | cut -d' ' -f2-)
fi

if [ -d "$AUDITS" ]; then
  mapfile -t dated < <(find "$AUDITS" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | grep -xE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | sort -r)
  for name in "${dated[@]:$KEEP_AUDITS}"; do remove "$AUDITS" "$name"; done
fi
exit 0
