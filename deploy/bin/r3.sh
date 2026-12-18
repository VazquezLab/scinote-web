#!/usr/bin/env bash
# R3, the one rollback: back to the quiesced pre-upgrade snapshot (release + data), with the Service routes closed until it passes.
# Usage: r3.sh                                     roll back the active upgrade (after its snapshot), or resume an interrupted R3
#        r3.sh --record run/upgrade-<UTC>.done --accept-loss-since <snapshot UTC of that record>
#                                                  roll back a FINALIZED upgrade: everything written since that snapshot (users, jobs,
#                                                  the acceptance edits) is discarded and only kept in the moved-aside data.failed-* tree
# Phases (run/upgrade.state, op=rollback): rollback (journal: stage, snapshot, target release, data_failed path written BEFORE anything is
# renamed) -> restored (data and current durable) -> archived as run/upgrade-<UTC>.rolledback once the routes reopened. Rerunning resumes:
# in phase rollback, an existing data_failed tree means data/ (if present) is a partial restore and is removed; otherwise data/ is still the
# original and is renamed now (never deleted). In phase restored nothing is restored again: close routes, start, smoke, reopen.
. "$(dirname "$0")/common.sh"

record=""; accept=""
while [ $# -gt 0 ]; do
  case "$1" in
    --record) record="${2:?}"; shift ;;
    --accept-loss-since) accept="${2:?}"; shift ;;
    *) die "usage: r3.sh [--record FILE --accept-loss-since UTC]" ;;
  esac
  shift
done
maint_lock 1800
trap forbid_starts EXIT
utc="$(date -u +%Y%m%dT%H%M%SZ)"
remaining_need() { echo $(( ($(state_get pgdata_bytes) * 3 + $(state_get storage_bytes)) * 12 / 10 )); }
num() { local v; v="$(state_get "$1" "${2:-$STATE_FILE}")"; [[ "$v" =~ ^[0-9]+$ ]] && echo "$v" || echo "${3:-0}"; }

if [ -f "$STATE_FILE" ]; then
  [ -z "$record" ] || die "an operation is active (op $(state_get op), phase $(state_get phase)); finish it first"
  case "$(state_get op):$(state_get phase)" in
    upgrade:started) die "the upgrade failed before its snapshot existed: use upgrade.sh --abort" ;;
    upgrade:snapshot|upgrade:migrated|upgrade:reopened)
      [ -f "$(state_get stage)/STAGE.ok" ] || die "the upgrade's stage $(state_get stage) is gone or incomplete"
      state_set op rollback phase rollback target "$(state_get old)" rollback_started "$utc"
      log "rolling back the upgrade to $(basename "$(state_get target)") from the local stage" ;;
    rollback:rollback|rollback:restored) log "resuming R3 (phase $(state_get phase))" ;;
    *) die "unknown state $(state_get op):$(state_get phase)" ;;
  esac
else
  [ -n "$record" ] || die "nothing to roll back (no active state); for a finalized upgrade use --record ... --accept-loss-since ..."
  [ -f "$record" ] || die "no record $record"
  snap="$(state_get snapshot "$record")"; snap_utc="$(state_get snapshot_utc "$record")"
  [ -n "$snap" ] && [ -n "$snap_utc" ] || die "$record has no snapshot"
  [ "$accept" = "$snap_utc" ] || die "--accept-loss-since must be $snap_utc: every write since then is discarded"
  # stage and verify the snapshot while still online (also installs a pruned release/SIFs); the stage is durable before the journal names it
  # staging downloads dump (<= pgdata) + mirror + release + SIFs and may reinstall a pruned release + SIFs; then the restore's own writes
  # (records written before release_bytes/sif_bytes existed count 3 GiB for them)
  art=$(( $(num release_bytes "$record" 1610612736) + $(num sif_bytes "$record" 1610612736) ))
  "$DEPLOY_DIR/bin/space-check.sh" $(( ($(num pgdata_bytes "$record") * 4 + $(num storage_bytes "$record") * 2 + art * 2) * 12 / 10 )) "staging + rollback"
  out="$("$DEPLOY_DIR/bin/restore.sh" --locked --stage-only "$snap")" || die "staging snapshot $snap failed (is its VERIFIED marker still retained?)"
  stage="$(printf '%s\n' "$out" | sed -n 's/^STAGE=//p' | tail -1)"; [ -f "$stage/STAGE.ok" ] || die "no verified stage"
  { grep -E '^(old|new|pgdata_bytes|storage_bytes|release_bytes|sif_bytes|snapshot|snapshot_utc)=' "$record"
    echo op=rollback; echo phase=rollback; echo "stage=$stage"; echo "target=$(state_get old "$record")"; echo "started=$utc"
    echo "rollback_started=$utc"; echo "record=$record"; } | state_write "$STATE_FILE"
  log "rolling back finalized upgrade $(basename "$record") to $(basename "$(state_get target)") (writes since $snap_utc discarded)"
fi
stage="$(state_get stage)"; target="$(state_get target)"

[ -f "$stage/STAGE.ok" ] || die "the stage $stage is missing or incomplete; nothing was changed"
# any failure from here on: routes closed and web/jobs/sync stopped (each attempted independently), state kept for a rerun
on_fail() {
  local rc=$? p; forbid_starts || log "WARNING: could not remove the allow marker"; [ $rc != 0 ] || return 0
  ( routes_close ) || log "WARNING: could not confirm the routes are closed"
  for p in jobs sync web; do ( units_stop "$p" ) || log "WARNING: could not stop $p"; done
  log "R3 FAILED (phase $(state_get phase)); fix the cause and rerun r3.sh"
}
trap on_fail EXIT
if [ "$(state_get phase)" = rollback ]; then
  routes_close
  units_stop jobs sync web db
  units_inactive db web jobs sync || die "units did not stop"
  tmpdb_stop                                      # a temporary postgres left by an interrupted restore is stopped for certain
  listeners="$(ss -Hltn "sport = :$PG_PORT")" || die "cannot list listeners"
  [ -z "$listeners" ] || die "something else still listens on port $PG_PORT; stop it first"
  data_failed="$(state_get data_failed)"
  if [ -z "$data_failed" ]; then data_failed="$SCINOTE_ROOT/data.failed-$(state_get rollback_started)"; state_set data_failed "$data_failed"; fi
  if [ -e "$data_failed" ] && [ -e "$DATA" ]; then log "removing the partial restore $DATA (the original is $data_failed)"; rm -rf "$DATA"; fi
  "$DEPLOY_DIR/bin/space-check.sh" "$(remaining_need)" "the restore"
  if [ ! -e "$data_failed" ] && [ -e "$DATA" ]; then
    mv -T "$DATA" "$data_failed"; fsync_path "$SCINOTE_ROOT"; log "moved data/ aside to $data_failed (kept, never deleted)"
  fi
  "$DEPLOY_DIR/bin/restore.sh" --locked --from-stage "$stage" || die "restore from the stage failed; fix the cause and rerun r3.sh"
  [ "$(current_release)" = "$target" ] || die "restored release is not the recorded target $target"
  allow_starts
  units_start db web sync
  "$DEPLOY_DIR/bin/smoke-test.sh" --no-jobs-unit || die "smoke test failed after the restore"
  if [ -n "${MAILTEST_TO:-}" ]; then "$DEPLOY_DIR/bin/mailtest" "$MAILTEST_TO" || log "WARNING: mailtest failed (reported, not a gate)"; fi
  units_start jobs
  "$DEPLOY_DIR/bin/smoke-test.sh" --jobs || die "worker smoke test failed after the restore"
  sync -f "$DATA"; fsync_path "$SCINOTE_ROOT"
  state_set phase restored
fi

# phase restored (also a rerun): nothing is restored again
routes_close
allow_starts
units_start db web sync jobs
"$DEPLOY_DIR/bin/smoke-test.sh" --jobs || die "smoke test failed"
routes_open
archived="$RUN_DIR/upgrade-$(state_get started).rolledback"; data_failed="$(state_get data_failed)"
# the archive is written durably while the active state still exists; removing the state is the last step, and a failed fsync after
# it must not take the (healthy, reopened) app offline
cat -- "$STATE_FILE" | state_write "$archived"
trap - EXIT; forbid_starts || true
rm -f "$STATE_FILE" || { log "could not remove $STATE_FILE (archive written); remove it by hand"; exit 1; }
fsync_path "$RUN_DIR" || log "WARNING: fsync of $RUN_DIR failed after removing the state"
log "R3 complete: $(basename "$target") back online. Kept for inspection (remove when no longer needed): $data_failed, $stage"
