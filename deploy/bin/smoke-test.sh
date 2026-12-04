#!/usr/bin/env bash
# Local smoke test (before any Tailscale step): HTTP answers on loopback and nothing listens beyond loopback.
. "$(dirname "$0")/common.sh"
fail=0
code="$(curl -s -o /dev/null -w '%{http_code}' -H 'X-Forwarded-Proto: https' "http://$BIND:$WEB_PORT/users/sign_in")"
[ "$code" = 200 ] && echo "web: sign-in page 200" || { echo "web: sign-in page returned $code" >&2; fail=1; }
if curl -s -m 3 "http://$BIND:$SYNC_PORT/health" >/dev/null; then echo "sync: health ok"; else echo "sync: no health response" >&2; fail=1; fi
bad="$(ss -Hltn | awk -v p="^($WEB_PORT|$SYNC_PORT|$PG_PORT)$" '{n=split($4,a,":"); port=a[n]; addr=substr($4,1,length($4)-length(port)-1); if (port ~ p && addr != "127.0.0.1" && addr != "[::1]") print $4}')"
[ -z "$bad" ] && echo "listeners: loopback only" || { echo "listeners NOT on loopback: $bad" >&2; fail=1; }
exit $fail
