#!/usr/bin/env bash
# One verified backup pair: both database dumps + a verified mirror of data/storage, uploaded with restic, then a VERIFIED marker snapshot.
# Usage: backup.sh               manual run (never pings the alert check)
#        backup.sh --scheduled   the hourly timer's run: after a verified backup, pings secrets/hc_ping (if present)
#        backup.sh --quiesced    only from upgrade.sh/r3.sh, which hold the maintenance lock with routes closed and web/jobs/sync stopped;
#                                keeps the dump dir and prints SNAPSHOT=<id> and DUMP=<dir> for the caller (no ping)
# Guarantee: a verified pair is a consistent point of the PRIMARY database (pg_dump snapshot) whose referenced original files are present in
# the snapshot and match the dump's own manifest (size + MD5). The cable DB holds only transient Action Cable rows.
# Repository and password come from secrets/restic_repository and secrets/restic_password (via *_FILE variables, never argv).
. "$(dirname "$0")/common.sh"

mode=manual
case "${1:-}" in --scheduled) mode=scheduled ;; --quiesced) mode=quiesced ;; '') ;; *) die "usage: backup.sh [--scheduled|--quiesced]" ;; esac
mkdir -p "$LOGS"
exec > >(tee -a "$LOGS/backup.log") 2>&1
utc="$(date -u +%Y%m%dT%H%M%SZ)"
log "backup run-$utc ($mode) starting"

if [ $mode = quiesced ]; then
  require_lock_held
  units_inactive web jobs sync || die "--quiesced: web, jobs and sync must be stopped"
  left="$(routes_status)" || die "--quiesced: cannot read the Service routes"
  [ -z "$left" ] || die "--quiesced: Service routes are not closed ($left)"
else
  maint_lock 0
  [ ! -e "$STATE_FILE" ] || die "an upgrade or rollback is in progress ($STATE_FILE); no backup until it is finished"
fi

rel="$(current_release)"; relname="${rel##*/}"
restic_check
# what the snapshot will carry must be restorable: the same checks restore.sh applies (tree manifest, SIF sha256)
verify_tree "$rel" >/dev/null || die "the current release does not match its manifest; not backing up an unrestorable release"
verify_release_images "$rel" || die "the current release's images do not verify; not backing up"
for s in db_password secret_key_base obt_ticket_secret obt_internal_secret; do secret_file_ok "$SECRETS/$s" || die "secrets/$s is not a valid secret file; restore would fail"; done
dump="$BACKUPS/dump/$utc"; mirror="$BACKUPS/mirror/storage"; mirror_root="$mirror"
# nothing is touched before these: a linked backups/ (another instance's?) or secrets/config would be archived as a link
for p in "$BACKUPS" "$BACKUPS/dump" "$BACKUPS/mirror" "$mirror_root" "$SECRETS" "$CONFIG"; do
  [ ! -L "$p" ] || die "$p is a symlink; refusing"
done
[ -d "$SECRETS" ] || die "$SECRETS is not a directory"
mkdir -p "$BACKUPS/dump"
# a dump dir left by a killed run (not a kept failure): mark it failed so the cleanup below bounds the disk use
for d in "$BACKUPS"/dump/2*; do [ -d "$d" ] && mv "$d" "$BACKUPS/dump/failed-${d##*/}"; done
prune_failed() {  # keep only the newest failed dump
  local keep; keep="$(find "$BACKUPS/dump" -mindepth 1 -maxdepth 1 -name 'failed-*' -printf '%f\n' | sort | tail -1)"
  find "$BACKUPS/dump" -mindepth 1 -maxdepth 1 -name 'failed-*' ! -name "$keep" -exec rm -rf {} + 2>/dev/null || true
}
prune_failed
mkdir -p "$dump" "$mirror"; chmod 700 "$BACKUPS"
failed() {
  [ -d "$dump" ] && mv "$dump" "$BACKUPS/dump/failed-$utc" 2>/dev/null || true
  prune_failed
  log "backup run-$utc FAILED: $*"; exit 1
}

# (1) dumps over TCP with the release's Postgres image
pgenv="$(mktemp "$RUN_DIR/.pgdump.XXXXXX")"; trap 'rm -f "$pgenv"' EXIT
load_secret pw db_password; env_line PGPASSWORD "$pw" > "$pgenv"; unset pw
for db in "$DB_NAME" "$CABLE_DB_NAME"; do
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --env-file "$pgenv" --bind "$dump:/dump" \
    "$(image_for PG "$rel")" pg_dump -Fc -h 127.0.0.1 -p "$PG_PORT" -U postgres -f "/dump/$db.dump" "$db" || failed "pg_dump $db"
done
cp "$rel/RELEASE" "$dump/RELEASE"

# (2) mirror the files (host rsync; new files land via temp file + rename, never in place)
rsync -a --delete "$STORAGE_DIR/" "$mirror/" || failed "rsync of data/storage"

# (3) verify the mirror against the dump's own manifest; one checksum repair of the failing files, then verify again
verify() {  # verify FAILED_LIST_FILE
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
    --bind "$DEPLOY_DIR/bin/verify-blobs.rb:/k/verify-blobs.rb:ro" --bind "$dump:/dump:ro" --bind "$mirror:/mirror:ro" --bind "$BACKUPS/.verify:/out" \
    "$(image_for APP "$rel")" ruby /k/verify-blobs.rb --root /mirror --dump "/dump/$DB_NAME.dump" --failed-list "/out/$1" --summary /out/summary
}
rm -rf "$BACKUPS/.verify"; mkdir -p "$BACKUPS/.verify"
if ! verify failed1; then
  [ -s "$BACKUPS/.verify/failed1" ] || failed "blob verification failed (manifest error or nothing repairable)"
  log "repairing $(tr -cd '\0' < "$BACKUPS/.verify/failed1" | wc -c) mirrored file(s) with rsync --checksum"
  rsync -a --checksum --from0 --files-from="$BACKUPS/.verify/failed1" "$STORAGE_DIR/" "$mirror/" || failed "checksum repair"
  verify failed2 || failed "blob verification failed after one repair"
fi
cp "$BACKUPS/.verify/summary" "$dump/BLOBS"

# (4) upload: dump + mirror + secrets + config + the release and the SIFs it names (dedup makes repeats cheap); exit 0 required
paths=("$dump" "$mirror" "$SECRETS" "$CONFIG" "$rel")
for img in $(release_images "$rel"); do paths+=("$IMAGES/$img"); done
restic_run backup --json --tag "run-$utc,deploy-$INSTANCE" "${paths[@]}" > "$BACKUPS/.verify/restic.json" \
  || failed "restic backup exited $? (3 = some files unreadable; no marker written)"
snap="$(python3 -I -c 'import json,sys
ids=[m["snapshot_id"] for m in map(json.loads, filter(str.strip, open(sys.argv[1]))) if m.get("message_type")=="summary"]
print(ids[-1] if ids else "")' "$BACKUPS/.verify/restic.json")"
[[ "$snap" =~ ^[0-9a-f]{64}$ ]] || failed "no snapshot id in restic output"
printf 'snapshot=%s\nutc=%s\nrelease=%s\nroot=%s\ninstance=%s\n%s\n' "$snap" "$utc" "$relname" "$SCINOTE_ROOT" "$INSTANCE" "$(cat "$dump/BLOBS")" \
  | restic_run backup --quiet --stdin --stdin-filename VERIFIED --tag "verified,run-$utc,deploy-$INSTANCE" \
  || failed "writing the VERIFIED marker failed (data snapshot $snap is NOT verified)"
echo "$utc snapshot=$snap release=$relname $(cat "$dump/BLOBS")" >> "$BACKUPS/VERIFIED.log"
log "backup run-$utc VERIFIED: snapshot $snap"

# (5) local cleanup
if [ $mode = quiesced ]; then
  echo "SNAPSHOT=$snap"; echo "DUMP=$dump"; exit 0
fi
rm -rf "$dump"

# bug reports (screenshots and recordings): their own snapshot (tag bugs), after the VERIFIED marker and best effort, so a problem with
# them never fails the ELN backup or its alert ping
if [ -d "$BUG_REPORT_DIR" ] && [ ! -L "$BUG_REPORT_DIR" ]; then
  restic_run backup --quiet --tag "bugs,deploy-$INSTANCE" --exclude '.tmp-*' --exclude '.lock' "$BUG_REPORT_DIR" \
    || log "WARNING: backing up the bug reports failed (the ELN backup above is verified)"
fi

# alert ping: scheduled runs only, after the marker, outside the maintenance lock; never logs the URL
[ $mode = scheduled ] || exit 0
exec 9>&-
if [ ! -e "$SECRETS/hc_ping" ]; then log "alert ping not configured"; exit 0; fi
url="$(<"$SECRETS/hc_ping")"
[[ "$url" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9._~/-]+$ ]] || { log "alert ping FAILED: secrets/hc_ping is not a plain https URL"; exit 0; }
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  rc=0; resp="$(printf 'url = "%s"\n' "$url" | curl -q -sS -m 10 -K - -w '\n%{http_code}' 2>/dev/null)" || rc=$?
  if [ $rc = 0 ] && [ "$resp" = $'OK\n200' ]; then log "alert ping accepted (attempt $attempt)"; exit 0; fi
  [ $attempt = 10 ] || sleep 60
done
log "alert ping FAILED after 10 attempts (the backup itself is verified)"
exit 0
