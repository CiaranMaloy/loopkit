#!/usr/bin/env bash
# Tests for install-host.sh on a temporary HOME (never the real ~/.claude).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

IH="$LOOPKIT_DIR/install-host.sh"
export HOME="$T/home"
S="$HOME/.claude/settings.json"
mkdir -p "$HOME/.claude"
printf '{\n  "theme": "dark",\n  "permissions": {\n    "deny": ["Read(~/.ssh/**)"]\n  }\n}\n' >"$S"
chmod 600 "$S"
cp "$S" "$T/orig.json"
backups() { find "$HOME/.claude" -maxdepth 1 -name 'settings.json.bak.*' | wc -l; }

echo "== dry run (default) changes nothing and prints a diff"
out="$("$IH" 2>&1)"; rc=$?
expect_rc 0 "$rc" "dry run exits 0"
cmp -s "$S" "$T/orig.json" && ok "settings.json unchanged without --apply" || bad "dry run changed settings.json"
[ "$(backups)" -eq 0 ] && ok "no backup on a dry run" || bad "dry run made a backup"
expect_contains "$out" '+    "defaultMode": "auto"' "diff shows the added defaultMode"
expect_contains "$out" "--apply" "says how to apply"

echo "== --apply merges, keeps existing keys, backs up"
out="$("$IH" --apply 2>&1)"; rc=$?
expect_rc 0 "$rc" "apply exits 0"
[ "$(jq -r .permissions.defaultMode "$S")" = auto ] && ok "permissions.defaultMode is auto" || bad "defaultMode: $(jq -c .permissions "$S")"
[ "$(jq -r .theme "$S")" = dark ] && ok "other top-level keys kept" || bad "theme lost"
[ "$(jq -c .permissions.deny "$S")" = '["Read(~/.ssh/**)"]' ] && ok "existing permissions.deny kept" || bad "deny rules lost"
[ "$(backups)" -eq 1 ] && ok "one backup written" || bad "backups: $(backups)"
b="$(find "$HOME/.claude" -maxdepth 1 -name 'settings.json.bak.*' | head -n 1)"
cmp -s "$b" "$T/orig.json" && ok "backup is the original file" || bad "backup differs from the original"
[ "$(stat -c %a "$S")" = 600 ] && ok "file mode kept (600)" || bad "mode: $(stat -c %a "$S")"
expect_contains "$out" "backup:" "reports the backup path"

echo "== idempotent: a second --apply changes nothing"
cp "$S" "$T/after1.json"
out="$("$IH" --apply 2>&1)"; rc=$?
expect_rc 0 "$rc" "second apply exits 0"
cmp -s "$S" "$T/after1.json" && ok "second apply leaves the file as is" || bad "second apply changed the file"
[ "$(backups)" -eq 1 ] && ok "no extra backup when nothing changes" || bad "backups: $(backups)"
expect_contains "$out" "already" "says it is already set"

echo "== another defaultMode is replaced (shown in the diff)"
jq '.permissions.defaultMode = "manual"' "$S" >"$T/x" && cat "$T/x" >"$S"
out="$("$IH" 2>&1)"
expect_contains "$out" '-    "defaultMode": "manual"' "diff shows the old mode"
expect_contains "$out" '+    "defaultMode": "auto"' "diff shows the new mode"
[ "$(jq -r .permissions.defaultMode "$S")" = manual ] && ok "still manual without --apply" || bad "changed without --apply"

echo "== missing settings.json is created; invalid JSON is refused"
rm -f "$S"
"$IH" --apply >/dev/null 2>&1; expect_rc 0 $? "creates a missing settings.json"
[ "$(jq -c . "$S")" = '{"permissions":{"defaultMode":"auto"}}' ] && ok "new file holds only the setting" || bad "new file: $(cat "$S")"
printf '{ not json' >"$S"
cp "$S" "$T/bad.json"
"$IH" --apply >/dev/null 2>"$T/err"; expect_rc 1 $? "invalid JSON refused"
cmp -s "$S" "$T/bad.json" && ok "invalid file left untouched" || bad "invalid file was changed"
expect_contains "$(cat "$T/err")" "not valid JSON" "says why"
"$IH" --force >/dev/null 2>&1; expect_rc 2 $? "unknown option rejected"

finish
