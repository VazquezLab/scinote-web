#!/usr/bin/env bash
# Run ONE SciNote process in the FOREGROUND (for systemd user units; each unit supervises exactly one process), or an admin command.
# Usage: scinote-run.sh db|web|jobs|sync|wait-db
#        scinote-run.sh exec CMD...     a command in the app image of the current release with the production environment, e.g.
#                                       exec bin/rails console | exec bin/rails db:migrate | exec bin/rake db:add_user
# This launcher's interface is a stable contract with the host-managed unit templates: `current/deploy/bin/scinote-run.sh <proc>`.
# A refusal because of configuration (including any check in common.sh) exits 78: the units do not restart on it.
DIE_CODE=78
. "$(dirname "$0")/common.sh"

refuse() { echo "${0##*/}: $*" >&2; exit 78; }
proc="${1:?usage: scinote-run.sh db|web|jobs|sync|wait-db|exec CMD...}"; shift
case "$proc" in db|web|jobs|sync|exec) apptainer_version_log ;; esac

case "$proc" in
  db)
    [ -f "$PGDATA_DIR/PG_VERSION" ] || refuse "no cluster in $PGDATA_DIR (first-run.sh or restore.sh)"
    rel="$(current_release)"; mkdir -p "$PGRUN_DIR"; img="$(image_for PG "$rel")"
    # mmap dynamic shared memory: containers can have a small /dev/shm (POSIX shm caused bus errors in the trial)
    exec "$APPTAINER_BIN" "${AX[@]}" --no-home --pwd / \
      --bind "$PGDATA_DIR:/var/lib/postgresql/data" --bind "$PGRUN_DIR:/var/run/postgresql" \
      "$img" postgres -D /var/lib/postgresql/data -p "$PG_PORT" \
        -c listen_addresses=127.0.0.1 -c unix_socket_directories=/var/run/postgresql -c dynamic_shared_memory_type=mmap ;;
  wait-db)
    DIE_CODE=1; wait_db; exit 0 ;;
  web|jobs)
    rel="$(current_release)"
    # wait for the database here (not in ExecStartPre: a refusal there would not be covered by RestartPreventExitStatus); a timeout is an
    # ordinary failure (exit 1), so systemd retries
    image_for PG "$rel" >/dev/null                  # a missing/invalid image is a configuration refusal (exit 78)
    wait_db                                         # exits 1 itself if the database never answers
    write_app_env "$RUN_DIR/$proc.env" "$proc"
    if [ "$proc" = web ]; then
      APP_EXEC_BUGS=1 APP_EXEC_REPLACE=1 app_exec run "$rel" "$RUN_DIR/web.env" bundle exec puma -C /usr/src/app/deploy/puma.rb
    else
      APP_EXEC_REPLACE=1 app_exec run "$rel" "$RUN_DIR/jobs.env" bundle exec rake jobs:work
    fi ;;
  sync)
    rel="$(current_release)"; img="$(image_for NODE "$rel")"
    envf="$RUN_DIR/sync.env"
    load_secret t obt_ticket_secret; load_secret i obt_internal_secret
    ENV_BUF=""; env_add OBT_TICKET_SECRET "$t"; env_add OBT_INTERNAL_SECRET "$i"; env_flush "$envf"; unset t i
    mkdir -p "$RUN_DIR/home" "$RUN_DIR/scratch"
    exec "$APPTAINER_BIN" "${AX[@]}" --home "$RUN_DIR/home" --bind "$RUN_DIR/scratch:/tmp" \
      --bind "$rel/addons/openbench_task_layout/sync:/sync" --pwd /sync --env-file "$envf" \
      --env "HOST=$BIND,PORT=$SYNC_PORT,RAILS_URL=http://$BIND:$WEB_PORT,RAILS_WEB_PORT=$WEB_PORT,RAILS_FORWARDED_PROTO=https" \
      --env "ALLOWED_ORIGINS=https://$PUBLIC_HOST" \
      "$img" node server.mjs ;;
  exec)
    [ $# -gt 0 ] || die "usage: scinote-run.sh exec CMD..."
    rel="$(current_release)"
    DIE_CODE=1; envf="$(mktemp "$RUN_DIR/.exec.XXXXXX")"; trap 'rm -f "$envf"' EXIT
    write_app_env "$envf" run
    APP_EXEC_BUGS=1 app_exec run "$rel" "$envf" "$@" ;;
  *) die "unknown process $proc" ;;
esac
