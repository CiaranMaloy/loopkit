#!/usr/bin/env bash
# Tests for notify.sh with a temporary config file and a stub curl (nothing is sent).
# Checks that tokens never appear on curl's command line.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

NOTIFY="$LOOPKIT_DIR/notify.sh"
CFG="$T/notify-config"
export LOOP_NOTIFY_ENV="$CFG"

# Stub curl: record argv, and the contents of any -K config file (process substitution).
stub curl "{ printf 'ARGV:'; printf ' %s' \"\$@\"; echo; } >>\"$T/curl.log\"
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = -K ]; then echo \"KFILE: \$(cat \"\$2\")\" >>\"$T/curl.log\"; shift; fi
  shift
done"

"$NOTIFY" >/dev/null 2>&1; expect_rc 2 $? "no message -> usage"
"$NOTIFY" hi >/dev/null 2>&1; expect_rc 1 $? "missing config -> error"

: >"$CFG"; chmod 600 "$CFG"
"$NOTIFY" hi >/dev/null 2>&1; expect_rc 1 $? "config without targets -> error"

echo "== ntfy without token"
printf 'NTFY_URL=https://ntfy.example/loop\n' >"$CFG"
rm -f "$T/curl.log"
"$NOTIFY" "gate 1 passed" 2>/dev/null; expect_rc 0 $? "ntfy send ok"
log="$(cat "$T/curl.log")"
expect_contains "$log" "https://ntfy.example/loop" "ntfy URL used"
expect_contains "$log" "gate 1 passed" "message sent"

echo "== tokens stay off the command line"
printf 'NTFY_URL=https://ntfy.example/loop\nNTFY_TOKEN=tk_SECRET_ntfy\nTELEGRAM_BOT_TOKEN=123:SECRET_tg\nTELEGRAM_CHAT_ID=42\n' >"$CFG"
rm -f "$T/curl.log"
"$NOTIFY" "hello" 2>/dev/null; expect_rc 0 $? "telegram + ntfy send ok"
argv="$(grep '^ARGV:' "$T/curl.log")"
kfile="$(grep '^KFILE:' "$T/curl.log")"
expect_not_contains "$argv" "SECRET_ntfy" "ntfy token not in curl argv"
expect_not_contains "$argv" "SECRET_tg" "telegram token not in curl argv"
expect_contains "$kfile" "SECRET_tg" "telegram token passed via -K config"
expect_contains "$kfile" "Bearer tk_SECRET_ntfy" "ntfy token passed via -K header"

echo "== loose permissions warn"
chmod 644 "$CFG"
"$NOTIFY" "x" 2>"$T/err" >/dev/null
expect_contains "$(cat "$T/err")" "expected 600" "warns about 644"
expect_not_contains "$(cat "$T/err")" "SECRET" "warning never prints secrets"

finish
