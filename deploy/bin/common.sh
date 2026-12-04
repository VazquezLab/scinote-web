# shellcheck shell=bash
# Shared settings for the deploy scripts. Sourced, not executed.
# Everything lives under SCINOTE_ROOT (default ~/scinote); override any value in $SCINOTE_ROOT/config/deploy.env.
set -euo pipefail

SCINOTE_ROOT="${SCINOTE_ROOT:-$HOME/scinote}"
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -f "$SCINOTE_ROOT/config/deploy.env" ] && . "$SCINOTE_ROOT/config/deploy.env"

REPO_URL="${REPO_URL:-https://github.com/VazquezLab/scinote-web.git}"
REPO_DIR="$SCINOTE_ROOT/repo"
RELEASES="$SCINOTE_ROOT/releases"
CURRENT="$SCINOTE_ROOT/current"
IMAGES="$SCINOTE_ROOT/images"
DATA="$SCINOTE_ROOT/data"
PGDATA_DIR="$DATA/pgdata"
PGRUN_DIR="$DATA/pgrun"
STORAGE_DIR="$DATA/storage"
SECRETS="$SCINOTE_ROOT/secrets"
CONFIG="$SCINOTE_ROOT/config"
RUN_DIR="$SCINOTE_ROOT/run"
LOGS="$SCINOTE_ROOT/logs"
BACKUPS="$SCINOTE_ROOT/backups"

# Loopback only. Ports are configurable so a rehearsal can run next to other services.
BIND=127.0.0.1
WEB_PORT="${WEB_PORT:-3000}"
SYNC_PORT="${SYNC_PORT:-3100}"
PG_PORT="${PG_PORT:-5432}"
PUBLIC_HOST="${PUBLIC_HOST:-scinote.example.ts.net}"     # the Tailscale Service name, set in deploy.env
SYNC_PATH="${SYNC_PATH:-/notes-sync/}"

APP_IMAGE="${APP_IMAGE:-$IMAGES/scinote.sif}"
PG_IMAGE="${PG_IMAGE:-$IMAGES/postgres18.sif}"
NODE_IMAGE="${NODE_IMAGE:-$IMAGES/node22.sif}"

DB_NAME="${DB_NAME:-scinote_production}"
CABLE_DB_NAME="${CABLE_DB_NAME:-scinote_cable_production}"

die() { echo "${0##*/}: $*" >&2; exit 1; }
need() { [ -e "$1" ] || die "missing $1${2:+ ($2)}"; }
secret() { need "$SECRETS/$1" "run first-run.sh"; cat "$SECRETS/$1"; }

# Write the app's environment to a 0600 file (credentials never appear on a command line).
write_app_env() {  # write_app_env FILE [build]
  local f="$1" mode="${2:-run}" tmp pw
  umask 077; mkdir -p "$RUN_DIR"; tmp="$(mktemp "$RUN_DIR/.env.XXXXXX")"
  {
    echo "RAILS_ENV=production"; echo "RAILS_SERVE_STATIC_FILES=true"; echo "RAILS_LOG_TO_STDOUT=true"
    echo "BUNDLE_PATH=/usr/src/app/vendor/bundle"; echo "BUNDLE_WITHOUT=development:test"
    echo "BUNDLE_APP_CONFIG=/usr/src/app/.bundle"   # the ruby base image points this at the read-only /usr/local/bundle
    echo "ACTIVESTORAGE_SERVICE=local"
    # Deface: on only to precompile the overrides into app/compiled_views during the build; at runtime it must be off, or every
    # override is applied a second time on top of the compiled views (the rehearsal showed two Notes panels, one never connecting).
    if [ "$mode" = build ]; then echo "DEFACE_ENABLED=true"; else echo "DEFACE_ENABLED=false"; fi
    echo "ENABLE_USER_REGISTRATION=false"; echo "ENABLE_RECAPTCHA=false"; echo "ENABLE_EMAIL_CONFIRMATIONS=false"
    echo "ENABLE_TEMPLATES_SYNC=false"
    echo "OBT_EXAMPLE_PROJECT=false"   # add-on: never create the "SciNote Examples" project (clean install)
    echo "WEB_SERVER_URL=$PUBLIC_HOST"
    if [ "$mode" = build ]; then
      # build-only values: never the runtime secrets, never stored after the build
      echo "SECRET_KEY_BASE=dummy"; echo "DATABASE_URL=postgresql://build@127.0.0.1:1/build"
      echo "OBT_TICKET_SECRET=$(openssl rand -hex 32)"; echo "OBT_INTERNAL_SECRET=$(openssl rand -hex 32)"
    else
      pw="$(secret db_password)"
      echo "RAILS_FORCE_SSL=${RAILS_FORCE_SSL:-1}"
      echo "SECRET_KEY_BASE=$(secret secret_key_base)"
      echo "DATABASE_URL=postgresql://postgres:${pw}@127.0.0.1:${PG_PORT}/${DB_NAME}"
      echo "CABLE_DATABASE_URL=postgresql://postgres:${pw}@127.0.0.1:${PG_PORT}/${CABLE_DB_NAME}"
      echo "OBT_TICKET_SECRET=$(secret obt_ticket_secret)"; echo "OBT_INTERNAL_SECRET=$(secret obt_internal_secret)"
      # Notes WebSocket through the Service: /notes-sync/ is stripped by Serve, the sync server sees /ws (no trailing slash: see the add-on's sync_url.rb)
      echo "OBT_SYNC_PUBLIC_URL=wss://${PUBLIC_HOST}${SYNC_PATH}ws"; echo "OBT_SYNC_PORT=$SYNC_PORT"
      echo "OBT_INTERNAL_ALLOWED_IPS=127.0.0.1"
    fi
  } > "$tmp"
  mv -f "$tmp" "$f"
}

# NODE_ENV is deliberately unset (as in upstream's Dockerfile.production): webpack still builds in production mode, while
# NODE_ENV=production switches babel.config.js to a plugin that package.json does not declare.

# Run a command in the app image with a release mounted at /usr/src/app (and a disk-backed /tmp: --containall's own /tmp is a
# small in-memory session dir, too small for yarn and document previews). APP_EXEC_REPLACE=1 replaces the shell (for units).
app_exec() {  # app_exec RELEASE_DIR ENV_FILE CMD...
  local rel="$1" envf="$2"; shift 2
  mkdir -p "$STORAGE_DIR" "$RUN_DIR/tmp" "$RUN_DIR/home" "$RUN_DIR/scratch" "$LOGS"
  ${APP_EXEC_REPLACE:+exec} apptainer exec --cleanenv --containall --home "$RUN_DIR/home" --pwd /usr/src/app \
    --bind "$rel:/usr/src/app" --bind "$STORAGE_DIR:/usr/src/app/storage" \
    --bind "$RUN_DIR/tmp:/usr/src/app/tmp" --bind "$LOGS:/usr/src/app/log" \
    --bind "$RUN_DIR/scratch:/tmp" \
    --env-file "$envf" \
    --env "PATH=/usr/src/app/bin:/usr/src/app/vendor/bundle/ruby/3.4.0/bin:/usr/share/nodejs/yarn/bin:/usr/local/bundle/bin:/usr/local/bin:/usr/bin:/bin" \
    "$APP_IMAGE" "$@"
}
