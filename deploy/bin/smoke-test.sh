#!/usr/bin/env bash
# Smoke test of a running instance (loopback; the Service is checked separately through its HTTPS name).
# Usage: smoke-test.sh [--no-jobs-unit] [--jobs] [--limits] [--alert]
#   default         the four units active; sign-in page 200 with the proxy header; sync /health; authenticated select 1; listeners loopback only
#   --no-jobs-unit  do not require the worker unit (upgrade/R3 start it after the first smoke)
#   --jobs          a real application job is enqueued and must be worked off within 90 s
#   --limits        61 MiB request bodies (fixed-length and chunked) must be refused with 413 (acceptance, and after Puma/ingress changes)
#   --alert         secrets/hc_ping is in place (mode 600, this user, one https URL) and the last scheduled ping result is shown
. "$(dirname "$0")/common.sh"

jobs=0; limits=0; alert=0; procs=(db web jobs sync)
for a in "$@"; do
  case "$a" in
    --jobs) jobs=1 ;; --limits) limits=1 ;; --alert) alert=1 ;; --no-jobs-unit) procs=(db web sync) ;;
    *) die "usage: smoke-test.sh [--no-jobs-unit] [--jobs] [--limits] [--alert]" ;;
  esac
done
rel="$(current_release)"
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*" >&2; fail=1; }

# units that were just started need a moment to boot (unit states are checked AFTER this wait, so a crash during boot is caught): wait up to SMOKE_WAIT seconds (default 180) for both answers
# probes: no user curl config (-q), never through a proxy; ok only if curl itself succeeded AND the status is exactly 200
probe() { local c rc=0; c="$(curl -q --noproxy '*' -s -o /dev/null -m "$1" -w '%{http_code}' "${@:2}")" || rc=$?; echo "${c:-000} (curl exit $rc)"; [ $rc = 0 ] && [ "$c" = 200 ]; }
deadline=$(( $(date +%s) + ${SMOKE_WAIT:-180} ))
while :; do
  web_ok=0; code="$(probe 20 -H 'X-Forwarded-Proto: https' "http://$BIND:$WEB_PORT/users/sign_in")" && web_ok=1
  sync_ok=0; scode="$(probe 5 "http://$BIND:$SYNC_PORT/health")" && sync_ok=1
  { [ $web_ok = 1 ] && [ $sync_ok = 1 ]; } || [ "$(date +%s)" -ge $deadline ] && break
  sleep 3
done
for p in "${procs[@]}"; do
  if "$SYSTEMCTL" --user is-active --quiet "$(unit "$p")"; then ok "unit $(unit "$p") active"; else bad "unit $(unit "$p") not active"; fi
done
[ $web_ok = 1 ] && ok "web: sign-in page 200" || bad "web: sign-in page returned $code"
[ $sync_ok = 1 ] && ok "sync: /health 200" || bad "sync: /health returned $scode"
if [ "$(psql_q "$rel" "$DB_NAME" 'select 1' 2>/dev/null)" = 1 ]; then ok "db: authenticated select 1"; else bad "db: select 1 failed"; fi
listeners="$(ss -Hltn | awk -v p="^($WEB_PORT|$SYNC_PORT|$PG_PORT)$" '{n=split($4,a,":"); port=a[n]; addr=substr($4,1,length($4)-length(port)-1); if (port ~ p) print addr ":" port}' | sort -u)"
nonlocal="$(printf '%s\n' "$listeners" | grep -v -E '^(127\.0\.0\.1|\[::1\]):' | grep . || true)"
for port in "$WEB_PORT" "$SYNC_PORT" "$PG_PORT"; do
  printf '%s\n' "$listeners" | grep -qx "127.0.0.1:$port" || bad "nothing listens on 127.0.0.1:$port"
done
[ -z "$nonlocal" ] && ok "listeners: loopback only ($(echo $listeners))" || bad "listeners NOT on loopback: $nonlocal"

if [ $jobs = 1 ]; then
  rc=0
  out="$("$DEPLOY_DIR/bin/scinote-run.sh" exec bin/rails runner '
    abort "destroy_failed_jobs must be false (a vanished row must mean success)" unless Delayed::Worker.destroy_failed_jobs == false
    job = NotificationCleanupJob.perform_later
    id = job.provider_job_id or abort "the queue adapter returned no job id"   # the Delayed::Job id, set at enqueue
    90.times do
      row = ActiveRecord::Base.uncached { Delayed::Job.find_by(id: id) }   # rails runner runs inside the executor: no query cache here
      if row.nil? then puts "JOB_DONE"; exit 0 end
      abort "job failed: #{row.last_error.to_s[0, 300]}" if row.failed_at
      sleep 1
    end
    abort "job #{id} not worked off within 90 s"
  ' 2>&1)" || rc=$?
  if [ $rc = 0 ] && [ "$(printf '%s\n' "$out" | tail -1)" = JOB_DONE ]; then ok "jobs: NotificationCleanupJob worked off"
  else bad "jobs (exit $rc): $(printf '%s\n' "$out" | tail -3)"; fi
fi

if [ $limits = 1 ]; then
  big="$RUN_DIR/scratch/limit-61MiB.bin"; mkdir -p "$RUN_DIR/scratch"
  head -c $((61 * 1024 * 1024)) /dev/zero > "$big"
  c1="$(curl -q --noproxy '*' -s -o /dev/null -m 120 -w '%{http_code}' -H 'X-Forwarded-Proto: https' -H 'Content-Type: application/octet-stream' \
        --data-binary "@$big" "http://$BIND:$WEB_PORT/users/sign_in" || true)"
  c2="$(curl -q --noproxy '*' -s -o /dev/null -m 120 -w '%{http_code}' -H 'X-Forwarded-Proto: https' -H 'Content-Type: application/octet-stream' \
        -H 'Transfer-Encoding: chunked' --data-binary "@$big" "http://$BIND:$WEB_PORT/users/sign_in" || true)"
  rm -f "$big"
  [ "$c1" = 413 ] && ok "limits: 61 MiB fixed-length body -> 413" || bad "limits: fixed-length body -> $c1"
  [ "$c2" = 413 ] && ok "limits: 61 MiB chunked body -> 413" || bad "limits: chunked body -> $c2"
fi

if [ $alert = 1 ]; then
  f="$SECRETS/hc_ping"
  if secret_file_ok "$f" && [ "$(stat -c '%a %U' "$f")" = "600 $(id -un)" ] && grep -qE '^https://[^[:space:]]+$' "$f"; then
    ok "alert: $f present, mode 600, owner $(id -un), one https URL"
  else
    bad "alert: $f missing, wrong mode/owner, or not one https URL"
  fi
  last="$(grep -E 'alert ping (accepted|FAILED|not configured)' "$LOGS/backup.log" 2>/dev/null | tail -1 || true)"
  echo "     last scheduled ping: ${last:-none yet} (compare with the check's last ping in the dashboard; it must be Up)"
fi

[ $fail = 0 ] && echo "smoke: PASS" || { echo "smoke: FAIL" >&2; exit 1; }
