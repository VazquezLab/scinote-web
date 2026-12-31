# shellcheck shell=bash
# Shared settings and helpers for the deploy scripts. Sourced, not executed.
# Everything lives under SCINOTE_ROOT (default ~/scinote); site settings come from $SCINOTE_ROOT/config/deploy.env.
# The root's directory name is the systemd instance name (units run %h/%i), so a root must be a direct child of $HOME.
set -euo pipefail
umask 077

SCINOTE_ROOT="${SCINOTE_ROOT:-$HOME/scinote}"
SCINOTE_ROOT="${SCINOTE_ROOT%/}"
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="$SCINOTE_ROOT/config"
# shellcheck source=/dev/null
[ -f "$CONFIG/deploy.env" ] && . "$CONFIG/deploy.env"

INSTANCE="${SCINOTE_ROOT##*/}"
REPO_URL="${REPO_URL:-https://github.com/VazquezLab/scinote-web.git}"
REPO_DIR="$SCINOTE_ROOT/repo"
RELEASES="$SCINOTE_ROOT/releases"
CURRENT="$SCINOTE_ROOT/current"
IMAGES="$SCINOTE_ROOT/images"
DATA="$SCINOTE_ROOT/data"
PGDATA_DIR="$DATA/pgdata"
PGRUN_DIR="$DATA/pgrun"
STORAGE_DIR="$DATA/storage"
ONTOLOGY_DIR="$DATA/ontology" # the pinned UBERON + CL release (deploy/bin/ontology.sh), read-only in the app at /ontology
SECRETS="$SCINOTE_ROOT/secrets"
RUN_DIR="$SCINOTE_ROOT/run"
LOGS="$SCINOTE_ROOT/logs"
BACKUPS="$SCINOTE_ROOT/backups"
TOOLS="$SCINOTE_ROOT/tools"
STATE_FILE="$RUN_DIR/upgrade.state"
ALLOW_MARKER="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/scinote-$INSTANCE.allow"

# Loopback only. Ports are configurable so a rehearsal can run next to production.
BIND=127.0.0.1
WEB_PORT="${WEB_PORT:-3000}"
SYNC_PORT="${SYNC_PORT:-3100}"
PG_PORT="${PG_PORT:-5432}"
PUBLIC_HOST="${PUBLIC_HOST:-scinote.example.ts.net}"     # the Tailscale Service's HTTPS name (deploy.env)
SERVICE_NAME="${SERVICE_NAME:-svc:scinote}"              # the Tailscale Service (deploy.env)
SYNC_PATH=/notes-sync/
PUMA_MAX_BODY_MB="${PUMA_MAX_BODY_MB:-60}"
# In-app bug reports (add-on bug_reports.rb): one folder per report, outside the root (R3 never touches it); a rehearsal gets its own.
BUG_REPORT_DIR="${BUG_REPORT_DIR:-$HOME/$INSTANCE-bugs}"
BUG_REPORT_REPO="${BUG_REPORT_REPO:-VazquezLab/scinote-web}"
DB_NAME=scinote_production
CABLE_DB_NAME=scinote_cable_production
APP_PATH="/usr/src/app/bin:/usr/src/app/vendor/bundle/ruby/3.4.0/bin:/usr/share/nodejs/yarn/bin:/usr/local/bundle/bin:/usr/local/bin:/usr/bin:/bin"

die() { echo "${0##*/}: $*" >&2; exit "${DIE_CODE:-1}"; }   # the unit launcher sets DIE_CODE=78 (configuration refusal: no restart loop)
log() { echo "${0##*/}: $(date -u +%FT%TZ) $*" >&2; }
need() { [ -e "$1" ] || die "missing $1${2:+ ($2)}"; }

# The kit never relies on PATH for Apptainer: deploy.env names the binary (see README, Apptainer upgrade/rollback).
APPTAINER_BIN="${APPTAINER_BIN:-}"; export -n APPTAINER_BIN
case "$APPTAINER_BIN" in /*) ;; *) die "set APPTAINER_BIN to an absolute path in $CONFIG/deploy.env" ;; esac
[ -x "$APPTAINER_BIN" ] || die "APPTAINER_BIN=$APPTAINER_BIN is not executable"
TAILSCALE_BIN="${TAILSCALE_BIN:-/usr/bin/tailscale}"; export -n TAILSCALE_BIN
# Apptainer reads option defaults from APPTAINER_*/SINGULARITY_* environment variables (e.g. APPTAINER_BIND): drop every one an operator shell
# may have exported, so each exec sees only the binds and options written here. APPTAINER_BIN is our own, kept as a plain shell variable.
while IFS= read -r _v; do unset "$_v"; done < <(compgen -e | grep -E '^(APPTAINER|SINGULARITY)' || true)
unset _v
SYSTEMCTL="${SYSTEMCTL:-systemctl}"

# ---- secrets and env files --------------------------------------------------------------------------------------------------------
# load_secret VAR NAME: read secrets/NAME into VAR in THIS shell (no command substitution that could hide a failed lookup).
# secret_file_ok PATH: THE rule for every secret file (runtime, backup preflight, restore stage): a regular file (not a symlink), one
# non-empty line without CR or NUL, at most one final LF.
secret_file_ok() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  python3 -I -c 'import sys
b = open(sys.argv[1], "rb").read()
b = b[:-1] if b.endswith(b"\n") else b
sys.exit(0 if b and not any(c in b for c in (b"\n", b"\r", b"\0")) else 1)' "$1"
}
load_secret() {
  local f="$SECRETS/$2" v
  secret_file_ok "$f" || die "secret $f is missing, a link, empty, or not exactly one line"
  v="$(cat -- "$f")" || die "cannot read $f"
  printf -v "$1" '%s' "$v"
}

# env_line KEY VALUE: one line of an Apptainer --env-file. With --no-eval, Apptainer takes a double-quoted value literally once \ " $ and `
# are backslash-escaped (verified on 1.5.5: spaces, $, quotes, # and ' survive unchanged). Newlines are refused.
env_quote() {  # env_quote KEY VALUE -> sets ENV_Q (in this shell; refusals exit here, never inside a command substitution)
  local v="$2"
  case "$v" in *$'\n'*|*$'\r'*) die "value of $1 contains a newline" ;; esac
  [[ "$1" =~ ^[A-Z_][A-Z0-9_]*$ ]] || die "bad env name $1"
  v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//\$/\\\$}"; v="${v//\`/\\\`}"
  ENV_Q="$1=\"$v\""
}
env_line() { env_quote "$1" "$2"; printf '%s\n' "$ENV_Q"; }
ENV_BUF=""
env_add() { env_quote "$1" "$2"; ENV_BUF+="$ENV_Q"$'\n'; }
# env_flush FILE: write the buffered lines in ONE checked write to a 0600 temp file, then rename (never a partial env file)
env_flush() {
  local f="$1" tmp
  mkdir -p "$(dirname "$f")"; tmp="$(mktemp "$(dirname "$f")/.env.XXXXXX")" || die "cannot create a temp file next to $f"
  if ! printf '%s' "$ENV_BUF" > "$tmp"; then rm -f "$tmp"; die "cannot write $f"; fi
  mv -fT -- "$tmp" "$f" || { rm -f "$tmp"; die "cannot publish $f"; }
  ENV_BUF=""
}

# write_app_env FILE MODE   MODE = build | web | jobs | run (admin commands, first-run, migrations, mailtest)
# Every secret is loaded and checked BEFORE the file is written; the file is created 0600 via temp + rename.
write_app_env() {
  local f="$1" mode="$2"
  local db_pw skb ticket internal smtp_pw="" pio_token="" bug_token="" cal_key=""
  case "$mode" in build|web|jobs|run) ;; *) die "write_app_env: bad mode $mode" ;; esac
  # protocols.io import (add-on README): on only with PROTOCOLS_IO_ENABLED=true AND the owner-supplied secrets/protocols_io_token;
  # the token reaches web (the import) and run (check_protocols_io.rb), never the worker or the build.
  case "${PROTOCOLS_IO_ENABLED-false}" in true|false) ;; *) die "PROTOCOLS_IO_ENABLED must be true or false (deploy.env)" ;; esac
  # posting bug reports to GitHub: only with BUG_REPORTS_GITHUB_ENABLED=true AND secrets/bug_report_token; the token reaches web only.
  case "${BUG_REPORTS_GITHUB_ENABLED-false}" in true|false) ;; *) die "BUG_REPORTS_GITHUB_ENABLED must be true or false (deploy.env)" ;; esac
  if [ "$mode" != build ]; then
    load_secret db_pw db_password; load_secret skb secret_key_base
    load_secret ticket obt_ticket_secret; load_secret internal obt_internal_secret
    # core configures SMTP auth only when user AND password are present: refuse a half-configured mailer (it would send unauthenticated)
    [ -n "${SMTP_ADDRESS:-}" ] && [ -n "${SMTP_DOMAIN:-}" ] && [ -n "${SMTP_USERNAME:-}" ] && [ -n "${MAIL_FROM:-}" ] && [ -n "${MAIL_REPLYTO:-}" ] \
      || die "mail settings incomplete: SMTP_ADDRESS, SMTP_DOMAIN, SMTP_USERNAME, MAIL_FROM and MAIL_REPLYTO must be set in deploy.env"
    load_secret smtp_pw smtp_password
    # add-on lab calendar: encrypts calendar feed URLs. Optional: without the file, feeds by URL stay off.
    if [ -e "$SECRETS/obt_calendar_key" ] || [ -L "$SECRETS/obt_calendar_key" ]; then load_secret cal_key obt_calendar_key; fi
    if [ "${PROTOCOLS_IO_ENABLED-false}" = true ] && { [ "$mode" = web ] || [ "$mode" = run ]; }; then
      load_secret pio_token protocols_io_token
    fi
    if [ "${BUG_REPORTS_GITHUB_ENABLED-false}" = true ] && [ "$mode" = web ]; then load_secret bug_token bug_report_token; fi
  fi
  ENV_BUF=""
  env_add RAILS_ENV production; env_add RAILS_SERVE_STATIC_FILES true; env_add RAILS_LOG_TO_STDOUT true; env_add RAILS_LOG_LEVEL info
  env_add BUNDLE_PATH /usr/src/app/vendor/bundle; env_add BUNDLE_WITHOUT development:test
  env_add BUNDLE_APP_CONFIG /usr/src/app/.bundle   # the ruby base image points this at the read-only /usr/local/bundle
  env_add ACTIVESTORAGE_SERVICE local; env_add ACTIVESTORAGE_ENABLE_VIPS true
  env_add ENABLE_USER_REGISTRATION false; env_add ENABLE_RECAPTCHA false; env_add ENABLE_EMAIL_CONFIRMATIONS false
  env_add ENABLE_TEMPLATES_SYNC false
  env_add TEAM_REPOSITORIES_LIMIT 0   # no cap on inventories per team (core default 6 hides "New inventory"; the lab's plan needs 7)
  env_add SCINOTE_OVE_ENABLED true    # sequence editor (bundled Open Vector Editor); core reads it with ENV.fetch, so unset = HTTP 500
  env_add OBT_EXAMPLE_PROJECT false   # add-on: never create the "SciNote Examples" project (clean install)
  [ -z "${OBT_NOTE_IMAGES_TEAM_BYTES:-}" ] || env_add OBT_NOTE_IMAGES_TEAM_BYTES "$OBT_NOTE_IMAGES_TEAM_BYTES"
  # add-on in_use.rb: who is copied when an item's "still using?" goes unanswered for two weeks (unset = nobody)
  [ -z "${OBT_LAB_MANAGER_EMAIL:-}" ] || env_add OBT_LAB_MANAGER_EMAIL "$OBT_LAB_MANAGER_EMAIL"
  # add-on holding_box.rb: the mail-in box (its SciNote code, e.g. SL123); unset = no mail-in box timer
  [ -z "${OBT_HOLDING_BOX:-}" ] || env_add OBT_HOLDING_BOX "$OBT_HOLDING_BOX"
  # add-on day boundaries (-80 C, in use, mail-in box); unset = America/New_York
  [ -z "${OBT_LAB_TIME_ZONE:-}" ] || env_add OBT_LAB_TIME_ZONE "$OBT_LAB_TIME_ZONE"
  # add-on lab calendar: more hosts a calendar feed may be fetched from (space or comma separated)
  [ -z "${OBT_CALENDAR_HOSTS:-}" ] || env_add OBT_CALENDAR_HOSTS "$OBT_CALENDAR_HOSTS"
  # Deface: on only to precompile the overrides into app/compiled_views during the build; at runtime it must be off, or every
  # override is applied a second time on top of the compiled views.
  if [ "$mode" = build ]; then
    env_add DEFACE_ENABLED true
    # build-only values: a neutral URL (never a real host name in the compiled tree), throwaway secrets, no database
    env_add WEB_SERVER_URL https://build.invalid
    env_add SECRET_KEY_BASE dummy; env_add DATABASE_URL postgresql://build@127.0.0.1:1/build
    local t1 t2; t1="$(openssl rand -hex 32)"; t2="$(openssl rand -hex 32)"
    env_add OBT_TICKET_SECRET "$t1"; env_add OBT_INTERNAL_SECRET "$t2"
  else
    env_add DEFACE_ENABLED false
    [ -z "${OBT_PI_USER_IDS:-}" ] || env_add OBT_PI_USER_IDS "$OBT_PI_USER_IDS"   # add-on: who gets the PI view (unset = nobody)
    env_add RAILS_FORCE_SSL 1
    env_add WEB_SERVER_URL "https://$PUBLIC_HOST"; env_add MAIL_SERVER_URL "https://$PUBLIC_HOST"
    env_add SECRET_KEY_BASE "$skb"
    env_add DATABASE_URL "postgresql://postgres:${db_pw}@127.0.0.1:${PG_PORT}/${DB_NAME}"
    env_add CABLE_DATABASE_URL "postgresql://postgres:${db_pw}@127.0.0.1:${PG_PORT}/${CABLE_DB_NAME}"
    env_add OBT_TICKET_SECRET "$ticket"; env_add OBT_INTERNAL_SECRET "$internal"
    # Notes WebSocket through the Service: Serve strips /notes-sync, the sync server sees /ws (no trailing slash: add-on sync_url.rb)
    env_add OBT_SYNC_PUBLIC_URL "wss://${PUBLIC_HOST}${SYNC_PATH}ws"; env_add OBT_SYNC_PORT "$SYNC_PORT"
    env_add OBT_INTERNAL_ALLOWED_IPS 127.0.0.1
    env_add PORT "$WEB_PORT"; env_add PUMA_MAX_BODY_MB "$PUMA_MAX_BODY_MB"
    env_add SMTP_ADDRESS "$SMTP_ADDRESS"; env_add SMTP_PORT "${SMTP_PORT:-587}"; env_add SMTP_DOMAIN "$SMTP_DOMAIN"
    env_add SMTP_USERNAME "$SMTP_USERNAME"; env_add SMTP_PASSWORD "$smtp_pw"
    env_add SMTP_AUTH_METHOD "${SMTP_AUTH_METHOD:-login}"; env_add SMTP_ENABLE_STARTTLS_AUTO "${SMTP_ENABLE_STARTTLS_AUTO:-true}"
    env_add MAIL_FROM "$MAIL_FROM"; env_add MAIL_REPLYTO "$MAIL_REPLYTO"
    [ -z "$pio_token" ] || env_add PROTOCOLS_IO_ACCESS_TOKEN "$pio_token"
    if [ -n "$bug_token" ]; then env_add OBT_BUG_REPORT_TOKEN "$bug_token"; env_add OBT_BUG_REPORT_REPO "$BUG_REPORT_REPO"; fi
    [ -z "$cal_key" ] || env_add OBT_CALENDAR_KEY "$cal_key"
    [ "$mode" != jobs ] || env_add SCINOTE_SCHEDULER_ENABLED true   # the scheduler runs in exactly one process: the worker
  fi
  env_flush "$f"
}

# ---- releases and images -------------------------------------------------------------------------------------------------------
current_release() { local r; r="$(readlink -f "$CURRENT" 2>/dev/null)" && [ -f "$r/RELEASE" ] || die "no active release ($CURRENT)"; echo "$r"; }
release_get() {  # release_get KEY [RELEASE_DIR]: a value from RELEASE (KEY=VALUE lines, never sourced)
  local rel="${2:-}"; [ -n "$rel" ] || rel="$(current_release)"
  local v; v="$(grep -m1 "^$1=" "$rel/RELEASE" | cut -d= -f2-)" || true
  [ -n "$v" ] || die "$rel/RELEASE has no $1"
  echo "$v"
}
# image_for KEY [RELEASE_DIR]   KEY = APP | PG | NODE. The exact SIF the release recorded (a name relative to images/), never the symlinks.
image_for() {
  local name; name="$(release_get "${1}_IMAGE_FILE" "${2:-}")"
  case "$name" in */*|.*|''|*[[:space:]]*|scinote.sif|postgres18.sif|node22.sif) die "bad image name '$name' in RELEASE" ;; esac
  [ -f "$IMAGES/$name" ] && [ ! -L "$IMAGES/$name" ] || die "image $IMAGES/$name named by the release is missing or not a regular file"
  echo "$IMAGES/$name"
}
# verify_release_images RELEASE_DIR [IMAGES_DIR]: every SIF the release names exists there with the recorded sha256.
verify_release_images() {
  local rel="$1" dir="${2:-$IMAGES}" k name sum
  for k in APP PG NODE; do
    name="$(release_get "${k}_IMAGE_FILE" "$rel")"; sum="$(release_get "${k}_IMAGE_SHA256" "$rel")"
    case "$name" in */*|.*|''|*[[:space:]]*|scinote.sif|postgres18.sif|node22.sif) echo "bad image name '$name'" >&2; return 1 ;; esac
    [ -f "$dir/$name" ] && [ ! -L "$dir/$name" ] || { echo "missing image (or not a regular file) $dir/$name" >&2; return 1; }
    [ "$(sha256sum "$dir/$name" | cut -d' ' -f1)" = "$sum" ] || { echo "sha256 mismatch: $dir/$name" >&2; return 1; }
  done
}
release_images() {  # names of the SIFs a release uses, one per line
  local k; for k in APP PG NODE; do release_get "${k}_IMAGE_FILE" "$1"; done
}
verify_tree() { python3 -I "$DEPLOY_DIR/bin/tree-manifest.py" verify "$1"; }

# ---- restic (host binary, official release, pinned) ---------------------------------------------------------------------------------
RESTIC_BIN="${RESTIC_BIN:-$TOOLS/restic-${RESTIC_VERSION:-unset}}"
RESTIC_REPO_FILE="$SECRETS/restic_repository"; RESTIC_PW_FILE="$SECRETS/restic_password"   # restore.sh may point these at a source repo
restic_check() {
  [ -x "$RESTIC_BIN" ] && [ -f "$RESTIC_BIN.sha256" ] || die "restic not installed ($RESTIC_BIN; run install-restic.sh)"
  [ "$(sha256sum "$RESTIC_BIN" | cut -d' ' -f1)" = "$(<"$RESTIC_BIN.sha256")" ] || die "$RESTIC_BIN does not match its recorded sha256"
  [ -s "$RESTIC_REPO_FILE" ] && [ -s "$RESTIC_PW_FILE" ] || die "restic repository/password files missing ($RESTIC_REPO_FILE, $RESTIC_PW_FILE)"
}
# credentials only through *_FILE variables (never argv); the cache lives in the root
restic_run() {
  # an operator's RESTIC_REPOSITORY / RESTIC_PASSWORD(_COMMAND) would conflict with the *_FILE variables: never inherited
  env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD -u RESTIC_PASSWORD_COMMAND \
    RESTIC_REPOSITORY_FILE="$RESTIC_REPO_FILE" RESTIC_PASSWORD_FILE="$RESTIC_PW_FILE" RESTIC_CACHE_DIR="$SCINOTE_ROOT/.cache/restic" \
    "$RESTIC_BIN" "$@"
}

# ---- running things -------------------------------------------------------------------------------------------------------------------
# Every container: clean environment, full containment (no automatic home/cwd/tmp mounts), values taken literally, no host filesystems.
AX=(exec --cleanenv --containall --no-eval --no-mount hostfs)

# A temporary PostgreSQL (first-run, restore) supervised by a named transient user unit, so a retry can stop it for certain even when the
# script that started it was killed: tmpdb_start PGDATA_DIR PGRUN_DIR PG_IMAGE / tmpdb_stop.
TMPDB_UNIT="scinote-tmpdb-$INSTANCE.service"
tmpdb_stop() {  # success = the unit no longer exists (collected), or it is stopped and its cgroup holds no process
  local i load act cg
  "$SYSTEMCTL" --user stop "$TMPDB_UNIT" 2>/dev/null || true
  for i in $(seq 1 30); do
    load="$("$SYSTEMCTL" --user show -p LoadState --value "$TMPDB_UNIT")" || die "cannot query $TMPDB_UNIT from the user manager"
    [ "$load" = not-found ] && return 0
    act="$("$SYSTEMCTL" --user show -p ActiveState --value "$TMPDB_UNIT")" || die "cannot query $TMPDB_UNIT from the user manager"
    if [ "$act" = inactive ] || [ "$act" = failed ]; then
      cg="$("$SYSTEMCTL" --user show -p ControlGroup --value "$TMPDB_UNIT")" || die "cannot query $TMPDB_UNIT from the user manager"
      # cgroup.procs always reports size 0; cgroup.events "populated 0" means no process in the cgroup or below it
      if [ -z "$cg" ] || [ ! -d "/sys/fs/cgroup$cg" ] || grep -qx 'populated 0' "/sys/fs/cgroup$cg/cgroup.events"; then "$SYSTEMCTL" --user reset-failed "$TMPDB_UNIT" 2>/dev/null || true; return 0; fi
    fi
    sleep 1
  done
  die "temporary postgres $TMPDB_UNIT did not stop (state $act); stop it before retrying"
}
# tmpdb_socket_query PGRUN_DIR PG_IMAGE SQL [DB]: one query over the temporary cluster's own Unix socket (password via a temp env file)
tmpdb_socket_query() (
  db="${4:-postgres}"
  load_secret pw db_password
  envf="$(mktemp "$RUN_DIR/.pg.XXXXXX")"; trap 'rm -f "$envf"' EXIT
  ENV_BUF=""; env_add PGPASSWORD "$pw"; env_flush "$envf"; unset pw
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --env-file "$envf" --bind "$1:/var/run/postgresql" "$2" \
    psql -X -q -t -A -v ON_ERROR_STOP=1 -h /var/run/postgresql -p "$PG_PORT" -U postgres -d "$db" -c "$3"
)
# tmpdb_clean_shutdown PGDATA_DIR PG_IMAGE: the cluster's control file says it was shut down cleanly (not killed)
tmpdb_clean_shutdown() {
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --bind "$1:/var/lib/postgresql/data:ro" "$2" pg_controldata /var/lib/postgresql/data \
    | grep -qE '^Database cluster state: +shut down$'
}
tmpdb_start() {
  tmpdb_stop
  systemd-run --user --quiet --collect --unit="$TMPDB_UNIT" -p KillMode=mixed -p KillSignal=SIGINT -p TimeoutStopSec=90 \
    /usr/bin/env -i PATH=/usr/bin:/bin HOME="$HOME" "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
    --bind "$1:/var/lib/postgresql/data" --bind "$2:/var/run/postgresql" "$3" postgres -D /var/lib/postgresql/data -p "$PG_PORT" -c listen_addresses=127.0.0.1 -c unix_socket_directories=/var/run/postgresql \
      -c dynamic_shared_memory_type=mmap
}

apptainer_version_log() { log "using $("$APPTAINER_BIN" --version) ($APPTAINER_BIN)"; }

# bug_report_dir_ready: creates the report folder on the host and says whether it can be mounted. Any problem only switches bug reports
# off (the app never creates the folder itself); it never stops SciNote.
bug_report_dir_ready() {
  local d="$BUG_REPORT_DIR"
  case "$d" in /*) ;; *) log "WARNING: BUG_REPORT_DIR is not an absolute path; bug reports are off"; return 1 ;; esac
  case "$d" in *:*|*,*) log "WARNING: BUG_REPORT_DIR must not contain ':' or ','; bug reports are off"; return 1 ;; esac
  mkdir -p -m 700 "$d" 2>/dev/null || true
  if [ -d "$d" ] && [ ! -L "$d" ] && [ -w "$d" ]; then return 0; fi
  log "WARNING: $d is not a writable directory (or is a symlink); bug reports are off"; return 1
}

# app_exec MODE RELEASE_DIR ENV_FILE CMD...   MODE = build (binds nothing live: the release's own tmp/ log/ storage/) | run.
# A disk-backed /tmp (--containall's own /tmp is a small in-memory dir, too small for yarn and document previews).
# APP_EXEC_REPLACE=1 replaces the shell (for units). APP_EXEC_BUGS=1 (web and exec only) mounts the bug report folder at /bug-reports.
app_exec() {
  local mode="$1" rel="$2" envf="$3" img; shift 3
  local extra=()
  img="$(image_for APP "$rel")"
  local binds=(--bind "$rel:/usr/src/app")
  # APP_EXEC_PGSOCK=1 (first-run): the temporary cluster's private socket dir is mounted at /var/run/postgresql
  [ -z "${APP_EXEC_PGSOCK:-}" ] || binds+=(--bind "$PGRUN_DIR:/var/run/postgresql")
  if [ "$mode" = build ]; then
    mkdir -p "$RUN_DIR/build-home" "$RUN_DIR/build-scratch"
    binds+=(--home "$RUN_DIR/build-home" --bind "$RUN_DIR/build-scratch:/tmp")
  else
    mkdir -p "$STORAGE_DIR" "$RUN_DIR/tmp" "$RUN_DIR/home" "$RUN_DIR/scratch" "$LOGS"
    binds+=(--home "$RUN_DIR/home" --bind "$STORAGE_DIR:/usr/src/app/storage" --bind "$RUN_DIR/tmp:/usr/src/app/tmp"
            --bind "$LOGS:/usr/src/app/log" --bind "$RUN_DIR/scratch:/tmp")
    if [ -d "$ONTOLOGY_DIR" ]; then binds+=(--bind "$ONTOLOGY_DIR:/ontology:ro"); fi
    if [ -n "${APP_EXEC_BUGS:-}" ] && bug_report_dir_ready; then
      binds+=(--bind "$BUG_REPORT_DIR:/bug-reports"); extra=(--env OBT_BUG_REPORT_DIR=/bug-reports)
    fi
  fi
  ${APP_EXEC_REPLACE:+exec} "$APPTAINER_BIN" "${AX[@]}" --pwd /usr/src/app "${binds[@]}" \
    --env-file "$envf" --env "PATH=$APP_PATH" ${extra[@]+"${extra[@]}"} "$img" "$@"
}

# pg_exec [RELEASE_DIR] -- CMD...: a command in the release's Postgres image with the cluster mounted (no secrets).
pg_exec() {
  local rel="$1" img; shift; [ "${1:-}" = -- ] && shift
  [ -n "$rel" ] || rel="$(current_release)" || return 1
  img="$(image_for PG "$rel")" || return 1
  mkdir -p "$PGRUN_DIR"
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
    --bind "$PGDATA_DIR:/var/lib/postgresql/data" --bind "$PGRUN_DIR:/var/run/postgresql" "$img" "$@"
}

# wait_db: the image is resolved first (a configuration refusal keeps the caller's DIE_CODE); a database that never answers is exit 1.
wait_db() {
  local rel img i; rel="$(current_release)" || exit "${DIE_CODE:-1}"; img="$(image_for PG "$rel")" || exit "${DIE_CODE:-1}"
  for i in $(seq 1 90); do
    "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / "$img" pg_isready -q -h 127.0.0.1 -p "$PG_PORT" && return 0; sleep 1
  done
  echo "${0##*/}: database not ready after 90 s" >&2; exit 1
}

# psql_q RELEASE_DIR DB SQL: run one query as postgres over TCP with the password from a temp env file; prints unaligned tuples.
psql_q() (   # subshell: its EXIT trap always removes the password file
  rel="$1"; db="$2"; sql="$3"
  img="$(image_for PG "$rel")" || exit 1
  load_secret pw db_password
  envf="$(mktemp "$RUN_DIR/.pg.XXXXXX")"; trap 'rm -f "$envf"' EXIT
  ENV_BUF=""; env_add PGPASSWORD "$pw"; env_flush "$envf"; unset pw
  "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / --env-file "$envf" "$img" \
    psql -X -q -t -A -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$PG_PORT" -U postgres -d "$db" -c "$sql"
)

# ---- units -------------------------------------------------------------------------------------------------------------------------
unit() { echo "scinote-$1@$INSTANCE.service"; }
units_stop() { local p; for p in "$@"; do "$SYSTEMCTL" --user stop "$(unit "$p")"; done; }
units_start() { local p; for p in "$@"; do "$SYSTEMCTL" --user start "$(unit "$p")" || die "starting $(unit "$p") failed"; done; }
units_inactive() {  # every named unit is positively inactive or failed (activating/deactivating/reloading count as running)
  local p st
  for p in "$@"; do
    st="$("$SYSTEMCTL" --user show -p ActiveState --value "$(unit "$p")")" || return 1
    [ "$st" = inactive ] || [ "$st" = failed ] || return 1
  done
}
# allow_starts: lets web/jobs/sync start while run/upgrade.state exists, for as long as THIS script runs (the unit gate checks that the
# PID's start time in /proc still matches; tmpfs, so it is gone after a reboot). forbid_starts in an EXIT trap removes it.
proc_starttime() { sed 's/.*) //' "/proc/$1/stat" | cut -d' ' -f20; }
allow_starts() { local t; t="$(mktemp "$ALLOW_MARKER.XXXXXX")"; echo "$$ $(proc_starttime $$)" > "$t"; mv -f "$t" "$ALLOW_MARKER"; }
forbid_starts() { rm -f "$ALLOW_MARKER"; }

# ---- locking and state --------------------------------------------------------------------------------------------------------------
# maint_lock [WAIT_SECONDS]: one lock for backup, upgrade, restore, R3. The fd is closed in every daemon/background child (9>&-).
maint_lock() {
  mkdir -p "$RUN_DIR"; chmod 700 "$RUN_DIR"
  exec 9>"$RUN_DIR/maintenance.lock"
  flock -w "${1:-0}" 9 || die "another maintenance operation (backup, upgrade, restore, R3) holds $RUN_DIR/maintenance.lock"
  export SCINOTE_MAINT_LOCKED="$SCINOTE_ROOT"
}
require_lock_held() { [ "${SCINOTE_MAINT_LOCKED:-}" = "$SCINOTE_ROOT" ] || die "--locked/--quiesced is only for callers holding the maintenance lock"; }

fsync_path() { python3 -I -c 'import os,sys
for p in sys.argv[1:]:
    fd=os.open(p, os.O_RDONLY); os.fsync(fd); os.close(fd)' "$@"; }
# state_write FILE: KEY=VALUE lines from stdin -> temp, fsync, rename, fsync dir (durable before the caller goes on)
state_write() {
  local f="$1" tmp; tmp="$(mktemp "$(dirname "$f")/.state.XXXXXX")" || die "cannot create a temp file for $f"
  cat > "$tmp" || { rm -f "$tmp"; die "cannot write $f"; }
  fsync_path "$tmp" || { rm -f "$tmp"; die "cannot fsync $f"; }
  mv -fT -- "$tmp" "$f" || { rm -f "$tmp"; die "cannot publish $f"; }
  fsync_path "$(dirname "$f")" || die "cannot fsync $(dirname "$f")"
}
state_get() { local v; v="$(grep -m1 "^$1=" "${2:-$STATE_FILE}" 2>/dev/null | cut -d= -f2-)" || true; echo "$v"; }
state_set() {  # state_set KEY VALUE [KEY VALUE ...]: rewrite the active state with these keys replaced/added
  local content line k out
  content="$(cat -- "$STATE_FILE")" || die "cannot read $STATE_FILE"
  [ -n "$content" ] || die "$STATE_FILE is empty"
  while [ $# -ge 2 ]; do
    out=""
    while IFS= read -r line; do k="${line%%=*}"; [ "$k" = "$1" ] || out+="$line"$'\n'; done <<< "$content"
    content="${out}$1=$2"; shift 2
  done
  printf '%s\n' "$content" | grep -v '^$' | state_write "$STATE_FILE"
}

# ---- Tailscale Service routes (D11: closed for the whole upgrade/rollback) ----------------------------------------------------------
# routes_status: one line per piece of this Service's serve config: "service-entry", "tcp <port> https=<bool> fwd=<target>",
# "web <host:port> <path>=<proxy>", "tun"; nothing at all = the Service has no entry (closed).
routes_status() {
  "$TAILSCALE_BIN" serve status --json | python3 -I -c '
import json, sys
svc = sys.argv[1]
try:
    cfg = json.load(sys.stdin) or {}
except ValueError:
    sys.exit("unparseable serve status")
services = cfg.get("Services") or {}
if svc not in services:
    sys.exit(0)
entry = services[svc] or {}
print("service-entry")
if entry.get("Tun"):
    print("tun")
for port, tcp in sorted((entry.get("TCP") or {}).items()):
    tcp = tcp or {}
    print("tcp %s https=%s fwd=%s" % (port, bool(tcp.get("HTTPS")), tcp.get("TCPForward") or "-"))
for hostport, h in sorted((entry.get("Web") or {}).items()):
    for path, handler in sorted(((h or {}).get("Handlers") or {}).items()):
        print("web %s %s=%s" % (hostport, path, (handler or {}).get("Proxy") or "(non-proxy handler)"))
' "$SERVICE_NAME"
}
# routes_close: remove every handler of this Service, then confirm none is left; if that cannot be confirmed, stop web and sync so nothing
# is served through a leftover route, and fail.
routes_close() {
  local left
  "$TAILSCALE_BIN" serve clear "$SERVICE_NAME" || log "tailscale serve clear failed; checking what is left"
  if ! left="$(routes_status)"; then left="(serve status unreadable)"; fi
  if [ -n "$left" ]; then
    log "Service routes still present or unknown after close: $left; stopping web and sync"
    units_stop sync web || true
    die "could not confirm that the Service routes are closed"
  fi
  log "Service routes closed"
}
# routes_open: add /notes-sync/ first, then /; require exactly the two loopback targets, else close again and fail.
routes_open() {
  local want got=""
  if ! "$TAILSCALE_BIN" serve --yes --service="$SERVICE_NAME" --https=443 --set-path="$SYNC_PATH" "http://$BIND:$SYNC_PORT" \
     || ! "$TAILSCALE_BIN" serve --yes --service="$SERVICE_NAME" --https=443 "http://$BIND:$WEB_PORT"; then
    routes_close || true; die "adding the Service routes failed; routes closed"
  fi
  # Tailscale 1.104 ignores advertisement errors when adding handlers: advertise explicitly and check it
  "$TAILSCALE_BIN" serve advertise "$SERVICE_NAME" || { routes_close || true; die "advertising $SERVICE_NAME failed; routes closed"; }
  want="$(printf '%s\n' service-entry "tcp 443 https=True fwd=-" "web $PUBLIC_HOST:443 /=http://$BIND:$WEB_PORT" \
    "web $PUBLIC_HOST:443 $SYNC_PATH=http://$BIND:$SYNC_PORT" | sort)"
  got="$(routes_status | sort)" || got="(serve status unreadable)"
  if [ "$got" != "$want" ]; then routes_close || true; die "unexpected Service routes after open: $got"; fi
  log "Service routes open (/ -> $WEB_PORT, $SYNC_PATH -> $SYNC_PORT)"
}
