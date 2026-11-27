#!/usr/bin/env bash
# Tests for staging-check.sh with stub gh, curl, getent, tailscale and notifier (no network).
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

SC="$LOOPKIT_DIR/staging-check.sh"
URL="https://h.example.ts.net:9281/health"
export CHECK_LIVE_NOTIFY="$STUB/fake-notify" POLL_INTERVAL=0
stub fake-notify "echo \"\$*\" >>\"$T/notified\""
stub getent "exit 2"
stub tailscale "echo 100.64.0.9"
# gh run list: STUB_RUNS is a space-separated list of states returned on successive calls.
stub gh "echo \"gh \$*\" >>\"$T/calls\"
n=\$(cat \"$T/gh.n\" 2>/dev/null || echo 0); echo \$((n+1)) >\"$T/gh.n\"
set -- \${STUB_RUNS:-success}; shift \$n 2>/dev/null || true; s=\"\${1:-\${STUB_LAST:-success}}\"
case \"\$s\" in
  none) echo '[]' ;;
  queued|in_progress) echo \"[{\\\"databaseId\\\":1,\\\"status\\\":\\\"\$s\\\",\\\"conclusion\\\":null,\\\"url\\\":\\\"u\\\"}]\" ;;
  *) echo \"[{\\\"databaseId\\\":1,\\\"status\\\":\\\"completed\\\",\\\"conclusion\\\":\\\"\$s\\\",\\\"url\\\":\\\"https://gh/run/1\\\"}]\" ;;
esac"
stub curl "echo \"\$*\" >>\"$T/curl.log\"; n=\$(cat \"$T/curl.n\" 2>/dev/null || echo 0); echo \$((n+1)) >\"$T/curl.n\"
set -- \${STUB_CODES:-200}; shift \$n 2>/dev/null || true; printf '%s' \"\${1:-\${STUB_CODE_LAST:-200}}\""
reset() { rm -f "$T/notified" "$T/calls" "$T/gh.n" "$T/curl.n" "$T/curl.log"; }

"$SC" >/dev/null 2>&1; expect_rc 2 $? "usage without --url"

echo "== deploy succeeds, staging healthy -> notify with link + summary"
reset
STUB_RUNS="in_progress success" "$SC" --url "$URL" --summary "PR #12: login fix" >/dev/null; rc=$?
expect_rc 0 "$rc" "healthy staging"
expect_contains "$(cat "$T/calls")" "--workflow deploy-staging --branch staging" "waits for deploy-staging on staging"
expect_contains "$(cat "$T/notified")" "[staging] live: https://h.example.ts.net:9281/" "notify has staging link"
expect_contains "$(cat "$T/notified")" "PR #12: login fix" "notify has summary"
expect_contains "$(cat "$T/curl.log")" "--resolve h.example.ts.net:9281:100.64.0.9" "Tailscale IP fallback"

echo "== deploy run failed -> exit 1, alert, no health check"
reset
STUB_RUNS="failure" "$SC" --url "$URL" >/dev/null; expect_rc 1 $? "failed deploy"
expect_contains "$(cat "$T/notified")" "FAILED (failure)" "deploy failure notified"
[ ! -f "$T/curl.log" ] && ok "no health check after failed deploy" || bad "curl called"

echo "== healthy only after retries"
reset
STUB_RUNS="success" STUB_CODES="502 502 200" "$SC" --url "$URL" >/dev/null; expect_rc 0 $? "becomes healthy"
[ "$(cat "$T/curl.n")" = 3 ] && ok "retried health 3 times" || bad "curl calls: $(cat "$T/curl.n")"

echo "== never healthy -> exit 1 and alert"
reset
STUB_RUNS="success" STUB_CODE_LAST=502 STUB_CODES="502" "$SC" --url "$URL" --wait 0 >/dev/null; expect_rc 1 $? "down after deploy"
expect_contains "$(cat "$T/notified")" "[staging] DOWN after deploy" "down notified"

echo "== no workflow run ever appears -> timeout"
reset
STUB_RUNS="none" STUB_LAST=none "$SC" --url "$URL" --wait 0 >/dev/null; expect_rc 1 $? "times out"
expect_contains "$(cat "$T/notified")" "timed out" "timeout notified"

echo "== read-only"
expect_not_contains "$(cat "$T/calls" 2>/dev/null)" "workflow run" "never triggers a workflow"
reset
"$SC" --url "$URL" --workflow "" --no-notify >/dev/null; expect_rc 0 $? "--workflow '' skips waiting"
[ ! -f "$T/notified" ] && ok "--no-notify sends nothing" || bad "notified"

finish
