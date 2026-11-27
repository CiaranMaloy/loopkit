#!/usr/bin/env bash
# Tests for check-live.sh with a stub curl and a stub notifier (no network).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

CL="$LOOPKIT_DIR/check-live.sh"
CONF="$T/live.conf"
export LIVE_URLS_FILE="$CONF" CHECK_LIVE_NOTIFY="$STUB/fake-notify"
stub fake-notify "echo \"\$*\" >>\"$T/notified\"; exit \${STUB_NOTIFY_RC:-0}"
# Stub curl: last arg is the URL; prints the code from STUB_CODES ("url=code ..."), default 200.
stub curl "url=\"\${@: -1}\"; echo \"\$*\" >>\"$T/curl.log\"
for pair in \${STUB_CODES:-}; do [ \"\${pair%=*}\" = \"\$url\" ] && { printf '%s' \"\${pair##*=}\"; exit 0; }; done
printf 200"
# Make the tailnet name resolvable-or-not deterministically: pretend DNS fails, tailscale answers.
stub getent "exit 2"
stub tailscale "echo 100.64.0.9"

printf '# comment\n\nhttps://h.example.ts.net:9081/ claw-hello\nhttps://h.example.ts.net:9082/ slot-2\n' >"$CONF"

echo "== all up"
out="$("$CL" --phase build-start)"; rc=$?
expect_rc 0 "$rc" "exit 0 when all up"
expect_contains "$out" "all 2 production URL(s) up [build-start]" "summary with phase"
expect_contains "$(cat "$T/curl.log")" "--resolve h.example.ts.net:9081:100.64.0.9" "falls back to Tailscale IP when DNS fails"
[ ! -f "$T/notified" ] && ok "no alert when healthy" || bad "alerted while healthy"

echo "== one down -> exit 1 and alert"
out="$(STUB_CODES="https://h.example.ts.net:9082/=502" "$CL" --phase fix-loop-end 2>"$T/err")"; rc=$?
expect_rc 1 "$rc" "exit 1 when any URL is down"
expect_contains "$out" "DOWN  slot-2" "down URL named"
expect_contains "$out" "UP    claw-hello" "other URLs still checked"
expect_contains "$(cat "$T/notified")" "PRODUCTION DOWN" "human alerted via notify"
expect_contains "$(cat "$T/notified")" "[fix-loop-end]" "alert names the phase"

echo "== unreachable (curl prints 000)"
rm -f "$T/notified"
STUB_CODES="https://h.example.ts.net:9081/=000" "$CL" >/dev/null 2>&1; expect_rc 1 $? "connection failure counts as down"
[ -f "$T/notified" ] && ok "alerted on connection failure" || bad "no alert"

echo "== notify failure still fails loudly"
STUB_NOTIFY_RC=1 STUB_CODES="https://h.example.ts.net:9081/=503" "$CL" >/dev/null 2>"$T/err"; rc=$?
expect_rc 1 "$rc" "still exit 1"
expect_contains "$(cat "$T/err")" "notify failed" "warns that the alert did not go out"

echo "== --no-notify, bad config"
rm -f "$T/notified"
STUB_CODES="https://h.example.ts.net:9081/=500" "$CL" --no-notify >/dev/null 2>&1; expect_rc 1 $? "--no-notify still fails"
[ ! -f "$T/notified" ] && ok "--no-notify sends nothing" || bad "notified despite --no-notify"
LIVE_URLS_FILE="$T/missing" "$CL" >/dev/null 2>&1; expect_rc 2 $? "missing config -> exit 2"
printf '# only comments\n' >"$T/empty.conf"
LIVE_URLS_FILE="$T/empty.conf" "$CL" >/dev/null 2>&1; expect_rc 2 $? "no URLs -> exit 2"

echo "== shipped config"
grep -qx 'https://homeserver.tail74994d.ts.net:9081/ claw-hello' "$LOOPKIT_DIR/live-urls.conf" \
  && ok "live-urls.conf starts with claw-hello :9081" || bad "live-urls.conf missing :9081"

finish
