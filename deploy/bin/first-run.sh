#!/usr/bin/env bash
# One-time initialization of an EMPTY installation: secrets, PostgreSQL cluster, schema, migrations, seed (one admin, no example data).
# Requires: an active release ($SCINOTE_ROOT/current), ADMIN_NAME + ADMIN_EMAIL and the mail block in config/deploy.env, and the
# owner-supplied secrets/smtp_password. Refuses unless data/ is empty. Never prints a secret.
# The configuration is validated (env file built) BEFORE data/ is touched; while it runs it holds the units' maintenance gate (state
# op=first-run, no allow marker), so no unit can start on a half-initialized cluster. A failed run leaves the gate and data/ for inspection:
# rerun first-run.sh once (it stops the temporary postgres for certain, then refuses because data/ is not empty), then remove data/ and
# run/upgrade.state and rerun.
. "$(dirname "$0")/common.sh"

maint_lock 0
tmpdb_stop                                         # a temporary postgres of an interrupted earlier run is stopped for certain (first!)
rel="$(current_release)"
# blank values make core's seed fall back to its published default admin: refuse them
[[ "${ADMIN_NAME:-}" =~ [^[:space:]] ]] && [[ "${ADMIN_EMAIL:-}" =~ ^[^[:space:]@]+@[^[:space:]@]+$ ]] \
  || die "set ADMIN_NAME and a valid ADMIN_EMAIL in $CONFIG/deploy.env"
[ ! -L "$DATA" ] || die "$DATA is a symlink"
if [ -e "$DATA" ]; then n="$(find "$DATA" -mindepth 1 -maxdepth 1 -printf x)" || die "cannot list $DATA"; [ -z "$n" ] || die "$DATA is not empty; first-run is for empty installs only"; fi
[ ! -e "$STATE_FILE" ] || die "$STATE_FILE exists (an earlier operation is unfinished)"
[ -s "$SECRETS/smtp_password" ] || die "place the owner-supplied $SECRETS/smtp_password (mode 600) first"

mkdir -p "$SECRETS" "$LOGS" "$RUN_DIR" "$BACKUPS"; chmod 700 "$SECRETS" "$RUN_DIR"
gen() { [ -s "$SECRETS/$1" ] || { openssl rand -hex "$2" > "$SECRETS/.$1.tmp" && mv "$SECRETS/.$1.tmp" "$SECRETS/$1"; }; chmod 600 "$SECRETS/$1"; }
gen db_password 24; gen secret_key_base 64; gen obt_ticket_secret 32; gen obt_internal_secret 32; gen admin_password 16
grep -qxE '[0-9a-f]{32,}' "$SECRETS/admin_password" || die "$SECRETS/admin_password is not a generated hex password; remove it and rerun"
chmod 600 "$SECRETS/smtp_password"
cmp -s "$SECRETS/obt_ticket_secret" "$SECRETS/obt_internal_secret" && die "secrets collided; delete them and rerun"

# validate everything the seed needs before any data exists (mail block, admin values, secrets)
envf="$(mktemp "$RUN_DIR/.first-run.XXXXXX")"
trap 'rm -f "$envf"' EXIT
write_app_env "$envf" run
load_secret admin_pw admin_password
ENV_BUF="$(<"$envf")"$'\n'; env_add ADMIN_NAME "$ADMIN_NAME"; env_add ADMIN_EMAIL "$ADMIN_EMAIL"; env_add ADMIN_PASSWORD "$admin_pw"
env_flush "$envf"; unset admin_pw

# hold the gate, then re-check that no unit runs
printf '%s\n' op=first-run phase=first-run "started=$(date -u +%Y%m%dT%H%M%SZ)" | state_write "$STATE_FILE"
units_inactive db web jobs sync || { rm -f "$STATE_FILE"; die "the units of $INSTANCE are running; stop them first"; }

listeners="$(ss -Hltn "sport = :$PG_PORT")" || die "cannot list listeners"
[ -z "$listeners" ] || { rm -f "$STATE_FILE"; die "something already listens on port $PG_PORT; the temporary cluster needs it"; }
mkdir -p "$PGDATA_DIR" "$PGRUN_DIR" "$STORAGE_DIR"; chmod 700 "$DATA" "$PGDATA_DIR"
echo "initializing PostgreSQL cluster in $PGDATA_DIR"
"$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --bind "$PGDATA_DIR:/var/lib/postgresql/data" \
  --bind "$SECRETS/db_password:/run/db_password" "$(image_for PG "$rel")" \
  initdb -D /var/lib/postgresql/data --username=postgres --pwfile=/run/db_password --auth=scram-sha-256 --encoding=UTF8 --locale=C.UTF-8 \
  > "$LOGS/initdb.log" 2>&1 || die "initdb failed; see $LOGS/initdb.log"

trap 'rm -f "$envf"; tmpdb_stop' EXIT
tmpdb_start "$PGDATA_DIR" "$PGRUN_DIR" "$(image_for PG "$rel")"
"$DEPLOY_DIR/bin/scinote-run.sh" wait-db
# the server that answered must be OUR temporary cluster: its unit runs and its postmaster.pid (written after it bound) names our port
"$SYSTEMCTL" --user is-active --quiet "$TMPDB_UNIT" && [ "$(sed -n 4p "$PGDATA_DIR/postmaster.pid" 2>/dev/null)" = "$PG_PORT" ] \
  || die "the temporary postgres does not own port $PG_PORT (another server answered?)"

echo "creating databases, loading schema, migrating, seeding (log: $LOGS/first-run.log)"
# Rails' blank? semantics (Unicode spaces too): a blank admin value would make the seed fall back to its published default admin
app_exec run "$rel" "$envf" bash -c 'set -euo pipefail
  ruby -e "%w[ADMIN_NAME ADMIN_EMAIL ADMIN_PASSWORD].each { |k| abort(%(#{k} is blank)) if ENV[k].to_s.match?(/\\A[[:space:]]*\\z/) }"
  rails db:create; rails db:schema:load; rails db:migrate; rails db:seed
  rails runner "u = User.find_by(email: ENV.fetch(%(ADMIN_EMAIL)).downcase); abort(%(seeded admin missing or password mismatch)) unless u&.valid_password?(ENV.fetch(%(ADMIN_PASSWORD))); puts %(ADMIN_OK)" | tail -1 | grep -qx ADMIN_OK' \
  > "$LOGS/first-run.log" 2>&1 || die "failed; see $LOGS/first-run.log"
rm -f "$envf"

# ---- assertions (all must hold) ----
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', expected '$3'" >&2; fail=1; fi; }
check "databases" "$(psql_q "$rel" postgres "select string_agg(datname, ',' order by datname) from pg_database where datname in ('$DB_NAME','$CABLE_DB_NAME')")" "$CABLE_DB_NAME,$DB_NAME"
check "extensions" "$(psql_q "$rel" "$DB_NAME" "select string_agg(extname, ',' order by extname) from pg_extension where extname in ('btree_gist','pg_trgm')")" "btree_gist,pg_trgm"
check "counts" "$(psql_q "$rel" "$DB_NAME" "select format('users=%s teams=%s projects=%s inventories=%s', (select count(*) from users), (select count(*) from teams), (select count(*) from projects), (select count(*) from repositories))")" "users=1 teams=1 projects=0 inventories=0"
versions="$(find "$rel/addons/openbench_task_layout/db/migrate" -name '*.rb' -printf '%f\n' | cut -d_ -f1 | sort)"
want_n="$(printf '%s\n' "$versions" | grep -c .)"
check "add-on migrations in the release" "$want_n" 10
check "add-on migrations applied" "$(psql_q "$rel" "$DB_NAME" "select count(*) from schema_migrations where version in ($(printf "'%s'," $versions | sed 's/,$//'))")" "$want_n"
check "admin is the configured user" "$(psql_q "$rel" "$DB_NAME" "select count(*) from users where email = lower('$(printf '%s' "$ADMIN_EMAIL" | sed "s/'/''/g")')")" 1
check "index obt_storage_slot_unique" "$(psql_q "$rel" "$DB_NAME" "select count(*) from pg_indexes where indexname = 'obt_storage_slot_unique'")" 1
[ $fail = 0 ] || die "first-run assertions failed (the installation is not usable as is; inspect, then wipe data/ and rerun)"

# stop the temporary postgres, require a clean shutdown, make data durable, then release the gate
tmpdb_stop; trap - EXIT
tmpdb_clean_shutdown "$PGDATA_DIR" "$(image_for PG "$rel")" || die "the new cluster was not shut down cleanly"
sync -f "$DATA"; fsync_path "$SCINOTE_ROOT" "$DATA"
rm -f "$STATE_FILE"; fsync_path "$RUN_DIR"
echo "admin: $ADMIN_EMAIL; password stored in $SECRETS/admin_password (mode 600): change it at the first login, then delete that file"
