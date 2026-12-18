#!/usr/bin/env bash
# Open, close or show this root's Tailscale Service routes (the same functions upgrade.sh and r3.sh use).
# Usage: routes.sh open|close|status
. "$(dirname "$0")/common.sh"
case "${1:-}" in
  open)
    maint_lock 0
    # never reopen in the middle of an interrupted upgrade/rollback/restore: that is the job of upgrade.sh / r3.sh
    if [ -e "$STATE_FILE" ] && [ "$(state_get phase)" != reopened ]; then
      die "$STATE_FILE exists (op $(state_get op), phase $(state_get phase)): finish it with upgrade.sh/r3.sh/restore.sh"
    fi
    routes_open ;;
  close) maint_lock 0; routes_close ;;
  status) routes_status ;;
  *) die "usage: routes.sh open|close|status" ;;
esac
