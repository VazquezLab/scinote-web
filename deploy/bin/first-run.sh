#!/usr/bin/env bash
# One-time initialization of an EMPTY installation: secrets, PostgreSQL cluster, schema, migrations, seed (admin only).
# Requires: an active release ($SCINOTE_ROOT/current) and ADMIN_NAME + ADMIN_EMAIL in $SCINOTE_ROOT/config/deploy.env.
# Refuses to run if a database cluster already exists. Prints where the generated admin password is stored, never the password.
. "$(dirname "$0")/common.sh"

need "$CURRENT/RELEASE" "build a release and link it as current first"
[ -n "${ADMIN_NAME:-}" ] && [ -n "${ADMIN_EMAIL:-}" ] || die "set ADMIN_NAME and ADMIN_EMAIL in $CONFIG/deploy.env"
[ -e "$PGDATA_DIR/PG_VERSION" ] && die "$PGDATA_DIR already holds a cluster; first-run is for empty installs only"
[ -n "$(ls -A "$STORAGE_DIR" 2>/dev/null)" ] && die "$STORAGE_DIR is not empty; first-run is for empty installs only"

umask 077
mkdir -p "$SECRETS" "$PGDATA_DIR" "$PGRUN_DIR" "$STORAGE_DIR" "$LOGS" "$RUN_DIR" "$BACKUPS"
chmod 700 "$SECRETS" "$PGDATA_DIR"
gen() { [ -s "$SECRETS/$1" ] || openssl rand -hex "$2" > "$SECRETS/$1"; }
gen db_password 24; gen secret_key_base 64; gen obt_ticket_secret 32; gen obt_internal_secret 32; gen admin_password 16
[ "$(cat "$SECRETS/obt_ticket_secret")" != "$(cat "$SECRETS/obt_internal_secret")" ] || die "secrets collided; delete and rerun"

pg() { apptainer exec --cleanenv --containall --no-home --pwd / --bind "$PGDATA_DIR:/var/lib/postgresql/data" --bind "$PGRUN_DIR:/var/run/postgresql" --bind "$SECRETS:/secrets" "$PG_IMAGE" "$@"; }
echo "initializing PostgreSQL cluster in $PGDATA_DIR"
pg initdb -D /var/lib/postgresql/data --username=postgres --pwfile=/secrets/db_password --auth=scram-sha-256 --encoding=UTF8 --locale=C.UTF-8 > "$LOGS/initdb.log"

"$DEPLOY_DIR/bin/scinote-run.sh" db > "$LOGS/first-run-db.log" 2>&1 &
dbpid=$!
trap 'kill -INT $dbpid 2>/dev/null || true; wait $dbpid 2>/dev/null || true' EXIT
"$DEPLOY_DIR/bin/scinote-run.sh" wait-db

envf="$RUN_DIR/first-run.env"; write_app_env "$envf"
{ echo "ADMIN_NAME=$(printf %q "$ADMIN_NAME")"; echo "ADMIN_EMAIL=$(printf %q "$ADMIN_EMAIL")"; echo "ADMIN_PASSWORD=$(cat "$SECRETS/admin_password")"; } >> "$envf"
rel="$(readlink -f "$CURRENT")"
echo "creating databases, loading schema, migrating, seeding (log: $LOGS/first-run.log)"
app_exec "$rel" "$envf" bash -c '
  set -euo pipefail
  rails db:create
  rails db:schema:load
  rails db:migrate
  rails db:seed
  rails runner "puts \"users=#{User.count} teams=#{Team.count} projects=#{Project.count} inventories=#{Repository.count}\""
' > "$LOGS/first-run.log" 2>&1 || { rm -f "$envf"; die "failed; see $LOGS/first-run.log"; }
rm -f "$envf"
tail -1 "$LOGS/first-run.log"
echo "admin: $ADMIN_EMAIL; password stored in $SECRETS/admin_password (mode 600)"
echo "expected: users=1 teams=1 projects=0 inventories=0 (a projects>0 here means the example-project patch is missing)"
