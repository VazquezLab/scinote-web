#!/usr/bin/env bash
# Run ONE SciNote process in the FOREGROUND (for systemd user units; each unit supervises exactly one process).
# Usage: scinote-run.sh db|web|jobs|sync|wait-db
. "$(dirname "$0")/common.sh"

pg_exec() {
  mkdir -p "$PGRUN_DIR"
  apptainer exec --cleanenv --containall --no-home --pwd / \
    --bind "$PGDATA_DIR:/var/lib/postgresql/data" --bind "$PGRUN_DIR:/var/run/postgresql" \
    "$PG_IMAGE" "$@"
}

case "${1:?usage: scinote-run.sh db|web|jobs|sync|wait-db}" in
  db)
    need "$PGDATA_DIR/PG_VERSION" "run first-run.sh"
    # mmap dynamic shared memory: containers can have a small /dev/shm (POSIX shm caused bus errors in the trial)
    exec apptainer exec --cleanenv --containall --no-home --pwd / \
      --bind "$PGDATA_DIR:/var/lib/postgresql/data" --bind "$PGRUN_DIR:/var/run/postgresql" \
      "$PG_IMAGE" postgres -D /var/lib/postgresql/data -p "$PG_PORT" \
        -c listen_addresses=127.0.0.1 -c unix_socket_directories=/var/run/postgresql -c dynamic_shared_memory_type=mmap ;;
  wait-db)
    for _ in $(seq 1 60); do
      pg_exec pg_isready -q -h 127.0.0.1 -p "$PG_PORT" && exit 0; sleep 1
    done
    die "database not ready after 60 s" ;;
  web)
    need "$CURRENT/RELEASE" "no active release"
    envf="$RUN_DIR/web.env"; write_app_env "$envf"
    rm -f "$RUN_DIR/tmp/pids/server.pid"
    # config/puma.rb only sets `port`, so bind explicitly to loopback here
    APP_EXEC_REPLACE=1 app_exec "$(readlink -f "$CURRENT")" "$envf" bin/rails server -b "$BIND" -p "$WEB_PORT" ;;
  jobs)
    need "$CURRENT/RELEASE" "no active release"
    envf="$RUN_DIR/jobs.env"; write_app_env "$envf"
    APP_EXEC_REPLACE=1 app_exec "$(readlink -f "$CURRENT")" "$envf" bundle exec rake jobs:work ;;
  sync)
    need "$CURRENT/RELEASE" "no active release"
    umask 077; envf="$RUN_DIR/sync.env"
    { echo "OBT_TICKET_SECRET=$(secret obt_ticket_secret)"; echo "OBT_INTERNAL_SECRET=$(secret obt_internal_secret)"; } > "$envf.tmp"
    mv -f "$envf.tmp" "$envf"
    mkdir -p "$RUN_DIR/home"
    exec apptainer exec --cleanenv --containall --home "$RUN_DIR/home" --bind "$RUN_DIR/scratch:/tmp" \
      --bind "$(readlink -f "$CURRENT")/addons/openbench_task_layout/sync:/sync" --pwd /sync \
      --env-file "$envf" \
      --env "HOST=$BIND,PORT=$SYNC_PORT,RAILS_URL=http://$BIND:$WEB_PORT,RAILS_FORWARDED_PROTO=https,ALLOWED_ORIGINS=https://$PUBLIC_HOST" \
      --env "OBT_SESSION_MS=${OBT_SESSION_MS:-300000},OBT_MAX_DOC_BYTES=${OBT_MAX_DOC_BYTES:-8388608}" \
      "$NODE_IMAGE" node server.mjs ;;
  *) die "unknown process $1" ;;
esac
