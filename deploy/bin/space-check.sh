#!/usr/bin/env bash
# Free-space gate for upgrade and R3: the WSL filesystem holding the root AND, on WSL, the Windows drive holding the VHDX (the virtual disk
# can grow by every byte written, so `df` inside WSL alone proves nothing). Read live; refuses when the Windows side cannot be read.
# Usage: space-check.sh BYTES [WHAT]     (callers pass only the writes still to come, with their margin)
#   deploy.env: WSL_VHDX_DRIVE=C (the drive letter); SPACE_CHECK_WINDOWS_FREE_BYTES=<n> overrides the live reading (drills only).
. "$(dirname "$0")/common.sh"

need="${1:?usage: space-check.sh BYTES [WHAT]}"; what="${2:-remaining writes}"
[[ "$need" =~ ^[0-9]+$ ]] || die "BYTES must be an integer"
gib() { awk -v b="$1" 'BEGIN { printf "%.1f GiB", b / 1073741824 }'; }
avail="$(df -B1 --output=avail "$SCINOTE_ROOT" | tail -1 | tr -d ' ')"
[[ "$avail" =~ ^[0-9]+$ ]] || die "cannot read free space of $SCINOTE_ROOT"
[ "$avail" -ge "$need" ] || die "not enough space on the WSL filesystem for $what: need $(gib "$need"), free $(gib "$avail")"
echo "space: WSL filesystem free $(gib "$avail") >= $(gib "$need") ($what)"

if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
  if [ -n "${SPACE_CHECK_WINDOWS_FREE_BYTES:-}" ]; then
    win="$SPACE_CHECK_WINDOWS_FREE_BYTES"; src="override"
  else
    drive="${WSL_VHDX_DRIVE:-}"; [[ "$drive" =~ ^[A-Za-z]$ ]] || die "set WSL_VHDX_DRIVE (the Windows drive letter of the WSL virtual disk) in deploy.env"
    ps="$(command -v powershell.exe || true)"; [ -n "$ps" ] || die "powershell.exe not reachable (WSL interop off?): cannot read the Windows drive's free space"
    win="$("$ps" -NoProfile -NonInteractive -Command "(Get-PSDrive -Name $drive).Free" 2>/dev/null | tr -d '\r ' || true)"; src="drive $drive:"
  fi
  [[ "$win" =~ ^[0-9]+$ ]] || die "cannot read the Windows drive's free space (got '$win')"
  [ "$win" -ge "$need" ] || die "not enough space on the Windows $src for $what: need $(gib "$need"), free $(gib "$win"). Free space on that drive (or wsl --shutdown and compact the VHDX), then rerun; the stage is kept."
  echo "space: Windows $src free $(gib "$win") >= $(gib "$need")"
fi
