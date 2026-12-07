#!/usr/bin/env bash
# Systemd user unit templates for every root of this user (instance = the root's directory name under $HOME).
# Usage: install-units.sh --templates                 copy deploy/systemd/* to ~/.config/systemd/user/ and reload (host provisioning, or a
#                                                     release that deliberately changes the templates; never run by restore/upgrade)
#        install-units.sh --enable INSTANCE [--now]   enable scinote@INSTANCE.target + scinote-backup@INSTANCE.timer with the INSTALLED
#                                                     templates (refuses if they are not installed); --now also starts them
# The templates' contract with every release: ExecStart=%h/%i/current/deploy/bin/scinote-run.sh <proc>, plus the maintenance gate
# (run/upgrade.state, the tmpfs allow marker, run/maintenance.lock).
set -euo pipefail
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNITS=(scinote-db@.service scinote-web@.service scinote-jobs@.service scinote-sync@.service scinote@.target scinote-backup@.service scinote-backup@.timer)
die() { echo "${0##*/}: $*" >&2; exit 1; }

case "${1:-}" in
  --templates)
    mkdir -p "$UNIT_DIR"
    for u in "${UNITS[@]}"; do install -m 0644 "$DEPLOY_DIR/systemd/$u" "$UNIT_DIR/$u"; done
    systemctl --user daemon-reload
    echo "templates installed in $UNIT_DIR" ;;
  --enable)
    inst="${2:?usage: install-units.sh --enable INSTANCE [--now]}"
    case "${3:-}" in ''|--now) ;; *) die "usage: install-units.sh --enable INSTANCE [--now]" ;; esac
    [ $# -le 3 ] || die "usage: install-units.sh --enable INSTANCE [--now]"
    # the fixed-name units of the first kit version would compete for the same root and ports
    for u in scinote-db.service scinote-web.service scinote-jobs.service scinote-sync.service scinote.target; do
      if [ -e "$UNIT_DIR/$u" ] || systemctl --user is-enabled --quiet "$u" 2>/dev/null || systemctl --user is-active --quiet "$u" 2>/dev/null; then
        die "legacy unit $u is still installed/enabled/active: systemctl --user disable --now $u, remove $UNIT_DIR/$u, daemon-reload"
      fi
    done
    [[ "$inst" =~ ^[A-Za-z0-9._-]+$ ]] || die "bad instance name $inst"
    [ -d "$HOME/$inst" ] || die "no root $HOME/$inst"
    for u in "${UNITS[@]}"; do [ -f "$UNIT_DIR/$u" ] || die "template $u is not installed (install-units.sh --templates, from the recovery bundle on a new host)"; done
    systemctl --user daemon-reload
    systemctl --user enable ${3:+--now} "scinote@$inst.target" "scinote-backup@$inst.timer"
    loginctl show-user "$USER" -p Linger 2>/dev/null | grep -qx Linger=yes || echo "WARNING: linger is off for $USER: units stop at logout and do not start at boot (admin: loginctl enable-linger $USER)" >&2
    echo "enabled scinote@$inst.target and scinote-backup@$inst.timer" ;;
  *) die "usage: install-units.sh --templates | --enable INSTANCE [--now]" ;;
esac
