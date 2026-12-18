#!/usr/bin/env bash
# Install the pinned official restic release binary for this root: tools/restic-<RESTIC_VERSION> (+ .sha256 of the binary).
# Usage: install-restic.sh          (RESTIC_VERSION and RESTIC_SHA256 from deploy.env; RESTIC_SHA256 = the official SHA256SUMS entry
#                                    of restic_<version>_linux_amd64.bz2, cross-checked by the owner on the GitHub release page)
# backup.sh / restore.sh check the installed binary against the recorded sha256 before every use. The binary (with deploy/) also goes
# into the recovery bundle.
. "$(dirname "$0")/common.sh"

ver="${RESTIC_VERSION:?set RESTIC_VERSION in deploy.env}"; sum="${RESTIC_SHA256:?set RESTIC_SHA256 in deploy.env}"
[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad RESTIC_VERSION $ver"
[[ "$sum" =~ ^[0-9a-f]{64}$ ]] || die "bad RESTIC_SHA256"
bin="$TOOLS/restic-$ver"
[ -e "$bin" ] && die "$bin already exists"
mkdir -p "$TOOLS"; tmp="$(mktemp -d "$TOOLS/.restic.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
url="https://github.com/restic/restic/releases/download/v$ver/restic_${ver}_linux_amd64.bz2"
curl -q -fsSL --proto '=https' -o "$tmp/r.bz2" "$url"
echo "$sum  $tmp/r.bz2" | sha256sum -c --quiet - || die "restic download does not match RESTIC_SHA256"
bunzip2 -c "$tmp/r.bz2" > "$tmp/restic"; chmod 500 "$tmp/restic"
"$tmp/restic" version | grep -q "restic $ver " || die "downloaded binary does not report version $ver"
sha256sum "$tmp/restic" | cut -d' ' -f1 > "$tmp/restic.sha256"
mv "$tmp/restic.sha256" "$bin.sha256"; mv -n "$tmp/restic" "$bin"
echo "installed $bin ($("$bin" version))"
