#!/usr/bin/env bash
# Restore a VERIFIED backup pair into this root (bare machine, drill, or R3).
# Usage: restore.sh [--locked] [--stage-only] [--source-repo FILE --source-password-file FILE] [--source-root-name NAME] SNAPSHOT_ID|--latest
#        restore.sh [--locked] --from-stage DIR
#   SNAPSHOT_ID      a data snapshot id named by a retained VERIFIED marker (full id or a unique prefix of >= 8 hex)
#   --latest         the newest VERIFIED marker of the source root (tag deploy-<name>, default: this root's name)
#   --source-*       read another root's repository (drills), leaving this root's own restic files untouched
#   --stage-only     restore + verify into restore-<UTC>/ and install the release dir and its SIFs at their final paths (if missing or
#                    invalid), then stop: no data is touched (R3 stages online, before going offline)
#   --from-stage DIR finish from an earlier verified stage (no repository access)
#   --locked         the caller (r3.sh) holds the maintenance lock
# Data: the new cluster and storage are built in data.restore-<UTC>/ and published as data/ only after verification; data/ must be absent or
# empty (R3 moves the old one aside first). Secrets: the app secrets come from the snapshot (cluster, Rails and sync must agree);
# secrets/restic_*, secrets/smtp_password, secrets/protocols_io_token and secrets/bug_report_token stay the target's (from the snapshot only where the target has none); config/deploy.env must be
# placed in the target first (from the password manager: it names APPTAINER_BIN, ports and the Service); secrets/hc_ping is never taken from
# a snapshot. The units are only enabled (installed templates), never started.
. "$(dirname "$0")/common.sh"

locked=0; stage_only=0; from_stage=""; src_name="$INSTANCE"; want=""
while [ $# -gt 0 ]; do
  case "$1" in
    --locked) locked=1 ;; --stage-only) stage_only=1 ;;
    --from-stage) from_stage="${2:?}"; shift ;;
    --source-repo) RESTIC_REPO_FILE="${2:?}"; shift ;;
    --source-password-file) RESTIC_PW_FILE="${2:?}"; shift ;;
    --source-root-name) src_name="${2:?}"; shift ;;
    --latest) want=latest ;;
    -*) die "unknown option $1" ;;
    *) want="$1" ;;
  esac
  shift
done
[ -n "$from_stage" ] || [ -n "$want" ] || die "usage: restore.sh [options] SNAPSHOT_ID|--latest  |  restore.sh --from-stage DIR"
if [ $locked = 1 ]; then require_lock_held; else maint_lock 0; fi
utc="$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$LOGS" "$RUN_DIR"; chmod 700 "$RUN_DIR"

kv() { grep -m1 "^$1=" "$2" | cut -d= -f2-; }
enable_units() {  # with the installed templates only (never installs them); part of the retryable finalization
  if [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/scinote@.target" ]; then
    "$DEPLOY_DIR/bin/install-units.sh" --enable "$INSTANCE" || die "enabling the units failed; rerun restore.sh to finish"
  else
    echo "unit templates are not installed: install-units.sh --templates (recovery bundle), then install-units.sh --enable $INSTANCE"
  fi
}

# A standalone restore killed after publishing data/ but before clearing its gate: finish it (receipt in data/ = this restore's id and
# current = its release), without restoring again.
if [ $locked = 0 ] && [ -f "$STATE_FILE" ] && [ "$(state_get op)" = restore ] && [ -f "$DATA/RESTORE.ok" ] \
   && [ "$(cat "$DATA/RESTORE.ok")" = "$(state_get restore_id)" ] && [ "$(readlink -f "$CURRENT")" = "$RELEASES/$(state_get release)" ]; then
  rid="$(state_get restore_id)"
  sync -f "$DATA"; fsync_path "$SCINOTE_ROOT" "$DATA"
  enable_units
  rm -f "$STATE_FILE"; fsync_path "$RUN_DIR"
  log "completed the interrupted restore $rid (data was already published)"; exit 0
fi
# a full restore needs an empty destination: refuse before downloading anything
if [ $stage_only = 0 ] && [ -n "$(ls -A "$DATA" 2>/dev/null)" ]; then
  die "$DATA is not empty (R3 moves it aside first; a drill restores into an empty root)"
fi
blobs_of() { grep -m1 '^blobs=' "$1"; }

stage_secrets_ok() {  # the app secrets the restore installs: the same rule as at runtime and in the backup preflight
  local s; for s in db_password secret_key_base obt_ticket_secret obt_internal_secret; do secret_file_ok "$1/tree/secrets/$s" || die "stage lacks a usable secrets/$s"; done
  [ ! -L "$1/tree/backups/mirror/storage" ] || die "the staged mirror is a symlink"
}
stage_verify() {  # stage_verify STAGE: release tree + SIFs (before running anything from them), then the mirror against the dump
  local st="$1" rel img dumpdir
  stage_secrets_ok "$st"
  rel="$st/tree/releases/$(kv release "$st/MARKER")"
  [ -f "$rel/RELEASE" ] || die "stage has no release dir $rel"
  verify_tree "$rel" >/dev/null || die "staged release does not match its manifest"
  verify_release_images "$rel" "$st/tree/images" || die "staged images do not match the release"
  dumpdir="$(kv dumpdir "$st/MARKER")"
  [ -f "$st/tree/$dumpdir/$DB_NAME.dump" ] || die "stage has no dump $dumpdir"
  img="$st/tree/images/$(release_get APP_IMAGE_FILE "$rel")"
  rm -rf "$st/verify"; mkdir -p "$st/verify"
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
    --bind "$DEPLOY_DIR/bin/verify-blobs.rb:/k/verify-blobs.rb:ro" --bind "$st/tree/$dumpdir:/dump:ro" \
    --bind "$st/tree/backups/mirror/storage:/mirror:ro" --bind "$st/verify:/out" "$img" \
    ruby /k/verify-blobs.rb --root /mirror --dump "/dump/$DB_NAME.dump" --summary /out/summary || die "staged files do not verify against the dump"
  [ "$(cat "$st/verify/summary")" = "$(blobs_of "$st/MARKER")" ] || die "staged blob counts differ from the marker"
}

# ---------------------------------------------------------------- 1. stage
if [ -n "$from_stage" ]; then
  stage="$(cd "$from_stage" && pwd)"
  [ -f "$stage/STAGE.ok" ] || die "$stage is not a completed stage"
  rel_name="$(kv release "$stage/MARKER")"
  verify_tree "$stage/tree/releases/$rel_name" >/dev/null || die "stage release no longer matches its manifest"
  verify_release_images "$stage/tree/releases/$rel_name" "$stage/tree/images" || die "stage images no longer match"
  stage_secrets_ok "$stage"
  log "using verified stage $stage (snapshot $(kv snapshot "$stage/MARKER"))"
else
  restic_check
  stage="$SCINOTE_ROOT/restore-$utc"; mkdir -p "$stage"
  markers="$(restic_run snapshots --json --tag "verified,deploy-$src_name" | python3 -I -c 'import json, re, sys
from datetime import datetime
def when(t):  # restic: RFC 3339 with up to 9 fractional digits and a numeric offset; compare as aware datetimes, not strings
    t = re.sub(r"(\.\d{6})\d+", r"\1", t).replace("Z", "+00:00")
    return datetime.fromisoformat(t)
for s in sorted(json.load(sys.stdin) or [], key=lambda s: when(s["time"]), reverse=True): print(s["id"])')"
  [ -n "$markers" ] || die "no VERIFIED markers for deploy-$src_name in the repository"
  [ "$want" = latest ] || { [ ${#want} -ge 8 ] && [[ "$want" =~ ^[0-9a-f]+$ ]]; } || die "snapshot id must be >= 8 hex characters"
  found=""; matches=""
  for m in $markers; do
    restic_run dump "$m" /VERIFIED > "$stage/MARKER.m" || die "cannot read marker $m"
    s="$(kv snapshot "$stage/MARKER.m")"
    if [ "$want" = latest ]; then found="$m"; cp "$stage/MARKER.m" "$stage/MARKER.tmp"; break; fi
    if [ "${s#"$want"}" != "$s" ]; then
      case " $matches " in *" $s "*) ;; *) matches="$matches $s" ;; esac
      [ -n "$found" ] || { found="$m"; cp "$stage/MARKER.m" "$stage/MARKER.tmp"; }
    fi
  done
  rm -f "$stage/MARKER.m"
  [ -n "$found" ] || die "no retained VERIFIED marker names snapshot $want (retained markers: $(echo $markers))"
  [ "$want" = latest ] || [ "$(echo $matches | wc -w)" = 1 ] || die "prefix $want matches several snapshots:$matches"
  snap="$(kv snapshot "$stage/MARKER.tmp")"; orig_root="$(kv root "$stage/MARKER.tmp")"
  run_utc="$(kv utc "$stage/MARKER.tmp")"
  { cat "$stage/MARKER.tmp"; echo "dumpdir=backups/dump/$run_utc"; echo "marker=$found"; } > "$stage/MARKER"; rm -f "$stage/MARKER.tmp"
  log "restoring snapshot $snap (run-$run_utc, release $(kv release "$stage/MARKER")) into $stage"
  restic_run restore "$snap:$orig_root" --target "$stage/tree" > "$LOGS/restore-$utc.log" 2>&1 || die "restic restore failed; see $LOGS/restore-$utc.log"
  stage_verify "$stage"
  sync -f "$stage/tree"; date -u +%FT%TZ > "$stage/STAGE.ok"; fsync_path "$stage/STAGE.ok" "$stage"
  rel_name="$(kv release "$stage/MARKER")"
  log "stage verified: $stage"
fi
srel="$stage/tree/releases/$rel_name"

# ---------------------------------------------------------------- 2. release dir and SIFs at their final paths (verified or replaced)
mkdir -p "$RELEASES" "$IMAGES"
exec 7>"$IMAGES/.publish.lock"; flock -w 3600 7 || die "image publication lock busy"
find "$IMAGES" -maxdepth 1 -name '.restore-*' -type f -delete          # leftovers of an interrupted restore (we hold the lock)
for img in $(release_images "$srel"); do
  sum=""; for k in APP PG NODE; do [ "$(release_get "${k}_IMAGE_FILE" "$srel")" != "$img" ] || sum="$(release_get "${k}_IMAGE_SHA256" "$srel")"; done
  f="$IMAGES/$img"
  if [ -f "$f" ] && [ ! -L "$f" ] && [ "$(sha256sum "$f" | cut -d' ' -f1)" = "$sum" ]; then continue; fi
  if [ -e "$f" ] || [ -L "$f" ]; then
    units_inactive db web jobs sync || die "installed $img is invalid; stop the units before it can be replaced"
    mv "$f" "$f.invalid-$utc"; log "moved an invalid $img aside"
  fi
  t="$(mktemp "$IMAGES/.restore-$img.XXXXXX")"
  if ! { cp "$stage/tree/images/$img" "$t" && chmod a-w "$t" && mv -n "$t" "$f"; }; then rm -f "$t"; die "installing $img failed"; fi
  rm -f "$t"
done
exec 7>&-
# an installed release with this name must be THIS release (same manifest, which also covers RELEASE): a different one is refused, a
# damaged copy of the same one is replaced
if [ -e "$RELEASES/$rel_name" ] && ! cmp -s "$RELEASES/$rel_name/RELEASE.files" "$srel/RELEASE.files"; then
  die "$RELEASES/$rel_name is a DIFFERENT release with the same name; rename or remove it deliberately, then rerun"
fi
if [ -e "$RELEASES/$rel_name" ] && ! verify_tree "$RELEASES/$rel_name" >/dev/null 2>&1; then
  units_inactive db web jobs sync || die "installed release $rel_name is invalid; stop the units before it can be replaced"
  chmod u+w "$RELEASES/$rel_name"; mv -T "$RELEASES/$rel_name" "$RELEASES/$rel_name.invalid-$utc"; log "moved an invalid release dir aside"
fi
if [ ! -e "$RELEASES/$rel_name" ]; then
  tmp="$RELEASES/.restore-$rel_name"; [ ! -e "$tmp" ] || { chmod -R u+w "$tmp"; rm -rf "$tmp"; }
  cp -a "$srel" "$tmp"; verify_tree "$tmp" >/dev/null || die "copied release does not verify"; mv -T "$tmp" "$RELEASES/$rel_name"
fi
verify_release_images "$RELEASES/$rel_name" || die "installed images do not verify"
if [ $stage_only = 1 ]; then echo "STAGE=$stage"; exit 0; fi

# ---------------------------------------------------------------- 3. data (built aside, published only when verified)
# A standalone restore holds the units' maintenance gate (state op=restore, no allow marker) from before the inactivity check until data/
# and current are durable, so no unit can start in between; an interrupted one is simply rerun. Under R3 (--locked) R3's state holds it.
[ -z "$(ls -A "$DATA" 2>/dev/null)" ] || die "$DATA is not empty (R3 moves it aside first; a drill restores into an empty root)"
created_gate=0
if [ $locked = 0 ]; then
  if [ -f "$STATE_FILE" ] && [ "$(state_get op)" != restore ]; then die "an upgrade/rollback is active (op $(state_get op)); use its own procedure"; fi
  if [ ! -f "$STATE_FILE" ]; then
    printf '%s\n' op=restore phase=restore "started=$utc" "restore_id=$utc-$$" "release=$rel_name" | state_write "$STATE_FILE"; created_gate=1
  else
    state_set restore_id "$utc-$$" release "$rel_name"
  fi
fi
restore_id="$(state_get restore_id)"
if ! units_inactive db web jobs sync; then
  [ $created_gate = 0 ] || { rm -f "$STATE_FILE"; fsync_path "$RUN_DIR"; }
  die "stop the units of $INSTANCE first"
fi
tmpdb_stop                                         # a temporary postgres left by an interrupted run (supervised unit) is stopped for certain
[ -z "$(ss -Hltn "sport = :$PG_PORT")" ] || die "something else listens on port $PG_PORT; stop it first"
for old in "$SCINOTE_ROOT"/data.restore-*; do [ -e "$old" ] && { log "removing a partial restore $old"; rm -rf "$old"; }; done

mkdir -p "$SECRETS"; chmod 700 "$SECRETS"
put_secret() { cp "$stage/tree/secrets/$1" "$SECRETS/.$1.tmp"; chmod 600 "$SECRETS/.$1.tmp"; mv -f "$SECRETS/.$1.tmp" "$SECRETS/$1"; }
for s in db_password secret_key_base obt_ticket_secret obt_internal_secret; do put_secret "$s"; done
for s in admin_password restic_repository restic_password smtp_password protocols_io_token bug_report_token; do
  [ -s "$SECRETS/$s" ] || { [ -s "$stage/tree/secrets/$s" ] && put_secret "$s"; } || true
done
[ -s "$SECRETS/smtp_password" ] || log "WARNING: no secrets/smtp_password: web and jobs will refuse to start until it is placed"

new="$SCINOTE_ROOT/data.restore-$utc"; mkdir -p "$new/pgdata" "$new/pgrun" "$new/storage"; chmod 700 "$new" "$new/pgdata"
pgimg="$(image_for PG "$RELEASES/$rel_name")"
"$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --bind "$new/pgdata:/var/lib/postgresql/data" --bind "$SECRETS/db_password:/run/db_password" \
  "$pgimg" initdb -D /var/lib/postgresql/data --username=postgres --pwfile=/run/db_password --auth=scram-sha-256 --encoding=UTF8 \
  --locale=C.UTF-8 > "$LOGS/restore-$utc-initdb.log" 2>&1 || die "initdb failed"
pgenv="$(mktemp "$RUN_DIR/.restore.XXXXXX")"
trap 'tmpdb_stop; rm -f "$pgenv"' EXIT
tmpdb_start "$new/pgdata" "$new/pgrun" "$pgimg"
load_secret pw db_password; env_line PGPASSWORD "$pw" > "$pgenv"; unset pw
pgc() { "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --env-file "$pgenv" --bind "$stage/tree/$(kv dumpdir "$stage/MARKER"):/dump:ro" "$pgimg" "$@"; }
for _ in $(seq 1 60); do pgc pg_isready -q -h 127.0.0.1 -p "$PG_PORT" && break; sleep 1; done
pgc pg_isready -q -h 127.0.0.1 -p "$PG_PORT" || die "temporary postgres did not start (journalctl --user -u $TMPDB_UNIT)"
for db in "$DB_NAME" "$CABLE_DB_NAME"; do
  pgc createdb -h 127.0.0.1 -p "$PG_PORT" -U postgres "$db"
  pgc pg_restore --exit-on-error --single-transaction -h 127.0.0.1 -p "$PG_PORT" -U postgres -d "$db" "/dump/$db.dump" \
    >> "$LOGS/restore-$utc.log" 2>&1 || die "pg_restore of $db failed; see $LOGS/restore-$utc.log"
done
counts="$(pgc psql -X -q -t -A -h 127.0.0.1 -p "$PG_PORT" -U postgres -d "$DB_NAME" \
  -c "select format('blobs=%s attachments=%s', (select count(*) from active_storage_blobs), (select count(*) from active_storage_attachments))")"
[ "$counts" = "$(blobs_of "$stage/MARKER")" ] || die "restored row counts ($counts) differ from the backup ($(blobs_of "$stage/MARKER"))"
tmpdb_stop; trap 'rm -f "$pgenv"' EXIT
tmpdb_clean_shutdown "$new/pgdata" "$pgimg" || die "the restored cluster was not shut down cleanly"

cp -a "$stage/tree/backups/mirror/storage/." "$new/storage/"
mkdir -p "$new/verify"
"$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
  --bind "$DEPLOY_DIR/bin/verify-blobs.rb:/k/verify-blobs.rb:ro" --bind "$stage/tree/$(kv dumpdir "$stage/MARKER"):/dump:ro" \
  --bind "$new/storage:/storage:ro" --bind "$new/verify:/out" "$(image_for APP "$RELEASES/$rel_name")" \
  ruby /k/verify-blobs.rb --root /storage --dump "/dump/$DB_NAME.dump" --summary /out/summary || die "restored files do not verify"
rm -rf "$new/verify"
[ $locked = 1 ] || echo "$restore_id" > "$new/RESTORE.ok"
sync -f "$new"

# publish: current first (without data the db unit refuses to start), then data/
ln -sfn "$RELEASES/$rel_name" "$SCINOTE_ROOT/.current.tmp"; mv -fT "$SCINOTE_ROOT/.current.tmp" "$CURRENT"
[ ! -d "$DATA" ] || rmdir "$DATA"
mv -T "$new" "$DATA"
mkdir -p "$LOGS" "$PGRUN_DIR"
fsync_path "$SCINOTE_ROOT" "$DATA"
enable_units
[ $locked = 1 ] || { rm -f "$STATE_FILE"; fsync_path "$RUN_DIR"; }
log "restored snapshot $(kv snapshot "$stage/MARKER") (release $rel_name) into $SCINOTE_ROOT ($counts)"
echo "next: start scinote@$INSTANCE.target, then smoke-test.sh --jobs; the stage $stage can be removed afterwards"
