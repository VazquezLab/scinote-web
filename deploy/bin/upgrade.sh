#!/usr/bin/env bash
# Upgrade this root to another (already built or promoted) release, with the Service routes closed for the whole maintenance (D11).
# Usage: upgrade.sh RELEASE_NAME     the upgrade (state file run/upgrade.state; phases started -> snapshot -> migrated -> reopened)
#        upgrade.sh --abort          after a crash BEFORE the pre-upgrade snapshot existed: back to the old release, routes reopened
#        upgrade.sh --finalize       after the operator checked HTTPS sign-in and a Notes save on a synthetic task: archive the state,
#                                    remove the local stage (hourly backups resume)
# Any failure after the snapshot: routes stay closed, web/jobs/sync stopped, state kept -> r3.sh. Writes made after the routes reopen are lost
# if R3 is used later (R3 returns to the quiesced pre-upgrade snapshot).
. "$(dirname "$0")/common.sh"

reopen_old() {  # old release still current: start everything, smoke, reopen, drop the state
  [ "$(current_release)" = "$(state_get old)" ] || die "current is not the old release; use r3.sh"
  allow_starts
  units_start db web jobs sync
  "$DEPLOY_DIR/bin/smoke-test.sh" --jobs || die "the old release does not pass the smoke test; state kept (investigate, then --abort again)"
  routes_open
  local old_name st; old_name="$(basename "$(state_get old)")"; st="$(state_get stage)"
  if [ -n "$st" ] && [ -d "$st" ]; then
    find "$st" -type d -exec chmod u+w {} + && rm -rf "$st" || die "could not remove the partial stage $st; state kept (remove it, then --abort)"
    log "removed the partial stage $st"
  fi
  rm -f "$STATE_FILE" || die "could not remove $STATE_FILE"
  fsync_path "$RUN_DIR" || log "WARNING: fsync of $RUN_DIR failed after removing the state"
  log "upgrade aborted: old release $old_name back online"
}

case "${1:-}" in
  --abort)
    maint_lock 1800; trap forbid_starts EXIT
    [ -f "$STATE_FILE" ] || die "no active upgrade"
    [ "$(state_get op)" = upgrade ] || die "the active state is not an upgrade ($(state_get op)); use r3.sh"
    [ -z "$(state_get snapshot)" ] || die "the pre-upgrade snapshot exists (phase $(state_get phase)): use r3.sh"
    reopen_old; exit 0 ;;
  --finalize)
    maint_lock 1800
    if [ ! -f "$STATE_FILE" ]; then
      # a finalize interrupted after archiving: remove the stages its records still name
      for rec in "$RUN_DIR"/upgrade-*.done; do
        st="$(state_get stage "$rec" 2>/dev/null)"; [ -n "$st" ] && [ -d "$st" ] || continue
        find "$st" -type d -exec chmod u+w {} +; rm -rf "$st"; log "removed stage $st"
      done
      exit 0
    fi
    [ "$(state_get op)" = upgrade ] && [ "$(state_get phase)" = reopened ] || die "only a reopened upgrade can be finalized (phase $(state_get phase))"
    stage="$(state_get stage)"; started="$(state_get started)"; done_rec="$RUN_DIR/upgrade-$started.done"
    { cat -- "$STATE_FILE" || exit 1; echo "finalized=$(date -u +%FT%TZ)"; } | state_write "$done_rec"
    rm -f "$STATE_FILE" || die "could not remove $STATE_FILE (the record $done_rec is written)"
    fsync_path "$RUN_DIR" || log "WARNING: fsync of $RUN_DIR failed after removing the state"
    # only the stage's directories are made writable: its files are hard links shared with the live mirror and keep their modes
    if [ -n "$stage" ] && [ -d "$stage" ]; then find "$stage" -type d -exec chmod u+w {} +; rm -rf "$stage"; fi
    log "upgrade finalized; record $done_rec (R3 from it: r3.sh --record $done_rec --accept-loss-since $(state_get snapshot_utc "$done_rec"))"
    exit 0 ;;
  -*|'') die "usage: upgrade.sh RELEASE_NAME | --abort | --finalize" ;;
esac

name="$1"; case "$name" in */*|.*) die "bad release name $name" ;; esac
new="$RELEASES/$name"
maint_lock 1800                                   # waits for an in-flight hourly backup
if [ -f "$STATE_FILE" ]; then die "an earlier operation is unfinished (op $(state_get op), phase $(state_get phase)): use upgrade.sh --abort, r3.sh or upgrade.sh --finalize"; fi
old="$(current_release)"
[ "$new" != "$old" ] || die "$name is already current"

# ---- preflight (nothing changes yet)
# the pre-upgrade backup dumps the running database: on a stopped instance it used to fail at pg_dump (then roll back) - say so first.
# Ask the database itself: after stopping the target its unit can still report active while nothing accepts connections.
"$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / "$(image_for PG "$old")" pg_isready -q -h 127.0.0.1 -p "$PG_PORT" ||
  die "the database is not answering on port $PG_PORT: start the instance first with systemctl --user start scinote@$INSTANCE.target, then run the upgrade again"
[ -f "$new/RELEASE" ] || die "no release $new (build-release.sh or promote-release.sh first)"
verify_tree "$new" || die "release $name does not match its manifest"
verify_release_images "$new" || die "images of $name do not verify"
verify_release_images "$old" || die "images of the current release do not verify (needed for a rollback)"
new_major="$("$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / "$(image_for PG "$new")" postgres --version | grep -oE '[0-9]+' | head -1)"
[ "$new_major" = "$(cat "$PGDATA_DIR/PG_VERSION")" ] || die "Postgres major changes ($(cat "$PGDATA_DIR/PG_VERSION") -> $new_major): a major upgrade is a separate procedure"
pg_b="$(du -sb "$PGDATA_DIR" | cut -f1)"; st_b="$(du -sb "$STORAGE_DIR" | cut -f1)"; rel_b="$(du -sb "$old" | cut -f1)"
sif_b=0; for img in $(release_images "$old"); do sif_b=$((sif_b + $(stat -c %s "$IMAGES/$img"))); done
# stage (dump <= pgdata, independent copies of the old release and its SIFs; the mirror is hard-linked) + a later rollback's writes
# + one more pgdata for what the migration itself may write before a rollback
"$DEPLOY_DIR/bin/space-check.sh" $(( (pg_b + rel_b + sif_b + 4 * pg_b + st_b) * 12 / 10 )) "the upgrade stage, the migration and a possible rollback"

on_exit() {
  local rc=$?
  forbid_starts || log "WARNING: could not remove the allow marker"
  [ $rc != 0 ] || return 0
  if [ -f "$STATE_FILE" ] && [ -z "$(state_get snapshot)" ]; then
    log "upgrade failed before the pre-upgrade snapshot: bringing the old release back"
    ( reopen_old ) || log "could not bring the old release back automatically: fix the cause, then upgrade.sh --abort"
  elif [ -f "$STATE_FILE" ]; then
    ( routes_close ) || log "WARNING: could not confirm the routes are closed"
    local p; for p in jobs sync web; do ( units_stop "$p" ) || log "WARNING: could not stop $p"; done
    log "upgrade FAILED in phase $(state_get phase); routes closed, state kept. Roll back with: $DEPLOY_DIR/bin/r3.sh"
  fi
}
trap on_exit EXIT
utc="$(date -u +%Y%m%dT%H%M%SZ)"
printf '%s\n' op=upgrade phase=started "started=$utc" "old=$old" "new=$new" "pgdata_bytes=$pg_b" "storage_bytes=$st_b" \
  "release_bytes=$rel_b" "sif_bytes=$sif_b" | state_write "$STATE_FILE"
log "upgrade $(basename "$old") -> $name"

routes_close
units_stop sync web jobs                          # sync first: it flushes open Notes to Rails
units_inactive web jobs sync || die "web/jobs/sync did not stop"
out="$("$DEPLOY_DIR/bin/backup.sh" --quiesced)" || die "the pre-upgrade backup failed"
snap="$(printf '%s\n' "$out" | sed -n 's/^SNAPSHOT=//p' | tail -1)"; dump="$(printf '%s\n' "$out" | sed -n 's/^DUMP=//p' | tail -1)"
[[ "$snap" =~ ^[0-9a-f]{64}$ ]] && [ -d "$dump" ] || die "the pre-upgrade backup did not report a snapshot"

# local durable stage for R3 (no backup PC needed), in restore.sh's stage layout: the kept dump, the hard-linked mirror (rsync never writes
# in place), independent copies of the old release, its SIFs and the app secrets; verified, then marked complete (STAGE.ok)
snap_utc="$(basename "$dump")"; stage="$BACKUPS/stage-$utc"; t="$stage/tree"
state_set stage "$stage"                          # journaled before it is populated, so --abort can remove a partial one
mkdir -p "$t/backups/dump" "$t/backups/mirror" "$t/releases" "$t/images"
mv -T "$dump" "$t/backups/dump/$snap_utc"
cp -al "$BACKUPS/mirror/storage" "$t/backups/mirror/storage"
cp -a "$old" "$t/releases/$(basename "$old")"
cp -a "$SECRETS" "$t/secrets"
for img in $(release_images "$old"); do cp -p "$IMAGES/$img" "$t/images/$img"; done
verify_tree "$t/releases/$(basename "$old")" >/dev/null || die "stage copy of the old release does not verify"
verify_release_images "$t/releases/$(basename "$old")" "$t/images" || die "stage copies of the old images do not verify"
printf '%s\n' "snapshot=$snap" "utc=$snap_utc" "release=$(basename "$old")" "root=$SCINOTE_ROOT" "instance=$INSTANCE" \
  "$(cat "$t/backups/dump/$snap_utc/BLOBS")" "dumpdir=backups/dump/$snap_utc" > "$stage/MARKER"
sync -f "$stage"; date -u +%FT%TZ > "$stage/STAGE.ok"; fsync_path "$stage/STAGE.ok" "$stage" "$BACKUPS"
state_set phase snapshot snapshot "$snap" snapshot_utc "$snap_utc"
log "pre-upgrade snapshot $snap verified; local stage $stage"

# ---- switch and migrate
# staging used space: re-check what is still to come (the migration's writes + a rollback's restore) before switching
"$DEPLOY_DIR/bin/space-check.sh" $(( (4 * pg_b + st_b) * 12 / 10 )) "the migration and a possible rollback"
units_stop db
ln -sfn "$new" "$SCINOTE_ROOT/.current.tmp"; mv -fT "$SCINOTE_ROOT/.current.tmp" "$CURRENT"; fsync_path "$SCINOTE_ROOT"
allow_starts
units_start db
"$DEPLOY_DIR/bin/scinote-run.sh" wait-db
[ "$(psql_q "$new" "$DB_NAME" 'select 1')" = 1 ] || die "database does not answer select 1"
"$DEPLOY_DIR/bin/scinote-run.sh" exec bin/rails db:migrate > "$LOGS/upgrade-$utc-migrate.log" 2>&1 || die "db:migrate failed; see $LOGS/upgrade-$utc-migrate.log"
state_set phase migrated
units_start web sync
"$DEPLOY_DIR/bin/smoke-test.sh" --no-jobs-unit || die "smoke test failed"
units_start jobs
"$DEPLOY_DIR/bin/smoke-test.sh" --jobs || die "worker smoke test failed"
routes_open
state_set phase reopened
log "upgrade to $name reopened. Now check HTTPS sign-in and a Notes save on a synthetic task, then: upgrade.sh --finalize"
