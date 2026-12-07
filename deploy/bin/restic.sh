#!/usr/bin/env bash
# Run the pinned restic against this root's repository (credentials via *_FILE variables, never argv), e.g. `restic.sh snapshots`.
. "$(dirname "$0")/common.sh"
restic_check
restic_run "$@"
