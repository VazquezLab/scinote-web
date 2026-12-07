#!/usr/bin/env bash
# Free-space gate for upgrade and R3: the WSL filesystem holding the root AND, on WSL, the Windows drive holding the VHDX (the virtual disk
# can grow by every byte written, so `df` inside WSL alone proves nothing). Read live; refuses when the Windows side cannot be read.
# Usage: space-check.sh BYTES [WHAT]     (callers pass only the writes still to come, with their margin)
#   deploy.env: WSL_VHDX_DRIVE=C (the drive letter); SPACE_CHECK_WINDOWS_FREE_BYTES=<n> overrides the live reading (drills only).
#   The Windows drive is read through WSL's own mount of it (/mnt/<letter>, a 9p/drvfs mount): no powershell.exe, which is often
#   unreachable from systemd services and machinectl sessions. The mount is verified first, so an unmounted (empty) /mnt/<letter> can
#   never report the WSL filesystem's own free space instead, and its source must be that drive letter. The value is Windows' available
#   space as served over 9p (point-in-time, uncached); on a volume with per-user quotas compare it with Windows' own figures first.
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
    mnt="/mnt/${drive,,}"
    # Open the drive's mountpoint ONCE; identify the mount through that descriptor (/proc/self/fdinfo mnt_id -> /proc/self/mountinfo) and read
    # free space with fstatvfs on the same descriptor, so an unmount in between cannot substitute the WSL filesystem. Accepted only: WSL's
    # standard DrvFs automount of this drive (mountpoint $mnt, source "C:\", fstype drvfs, or 9p with aname=drvfs and trans=fd). Anything
    # else (virtio-9p tag sources, remote 9p, virtiofs, not mounted) fails closed.
    win="$(/usr/bin/python3 -I - "$mnt" "${drive^^}:\\" <<'PYEOF'
import os, sys
mnt, want = sys.argv[1], sys.argv[2]
try:
    fd = os.open(mnt, os.O_RDONLY | os.O_DIRECTORY)
except OSError as e:
    sys.exit(f"cannot open {mnt}: {e.strerror}")
mnt_id = next(l.split()[1] for l in open(f"/proc/self/fdinfo/{fd}") if l.startswith("mnt_id:"))
for line in open("/proc/self/mountinfo"):
    left, _, right = line.rstrip("\n").partition(" - ")
    f = left.split()
    if f[0] != mnt_id:
        continue
    fstype, source, sopts = (right.split(" ", 2) + ["", ""])[:3]
    source = source.replace("\\134", "\\")
    opts = sopts.split(",")
    ok = (f[4] == mnt and source == want and
          (fstype == "drvfs" or (fstype == "9p" and "trans=fd" in opts and any(o.startswith("aname=drvfs;") for o in opts))))
    if not ok:
        sys.exit(f"{mnt} is not WSL's standard DrvFs automount of {want} (mount '{f[4]}', source '{source}', fstype '{fstype}')")
    st = os.fstatvfs(fd)
    print(st.f_bavail * st.f_frsize)
    break
else:
    sys.exit(f"{mnt}: mount id {mnt_id} not found")
PYEOF
)" || die "cannot read the free space of drive $drive: through $mnt (see above); supported: WSL DrvFs automount (9p or drvfs, not virtiofs)"
    src="drive $drive:"
  fi
  [[ "$win" =~ ^[0-9]+$ ]] || die "cannot read the Windows drive's free space (got '$win')"
  [ "$win" -ge "$need" ] || die "not enough space on the Windows $src for $what: need $(gib "$need"), free $(gib "$win"). Free space on that drive (or wsl --shutdown and compact the VHDX), then rerun; the stage is kept."
  echo "space: Windows $src free $(gib "$win") >= $(gib "$need")"
fi
